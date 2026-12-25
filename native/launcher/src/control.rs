//! Native control: the phone drives itself without XCTest (26 Dec 2026, for Ishoki; Ishara asked to
//! "rebuild control from scratch" so no automation session, UI Automation switch or passcode is needed).
//!
//! On the launcher's own loopback tunnel (the one iPhone History reads the screen on), this sends
//! touches, keys and hardware buttons through CoreDevice HID (universalhidservice / indigo), takes
//! screenshots through DVT, and opens apps through CoreDevice AppService. iOS 27 drops every
//! synthetic HID event unless a displayservice screen stream is open, so input holds one open
//! while it is used and closes it after a few idle seconds (iOS shows its "viewed remotely" notice
//! while it is open).
//!
//! Techniques from Poki's own Mac bridge (native/bridge: stream.rs, gesture.rs, main.rs; AGPL-3.0,
//! itself from jkcoxson/idevice tools, MIT) and from EliotAndres/iphone-use-app's idevice-patch/probe.rs
//! (AGPL-3.0): reports stamped with this phone's own clock, a hold after the last report so the
//! release is not lost, and a short wait after the stream opens before the first event.
//!
//! One request at a time (a lock). Coordinates are 0..=65535 on both axes of the screen as the owner
//! sees it (portrait panel space); the app converts from points.

use crate::device::{Device, Failure, Pairing};
use idevice::{
    ReadWrite, RsdService,
    core_device::{
        AppServiceClient, CallInfoBlob, DisplayServiceClient, build_screen_audio_offer, build_screen_video_offer,
        build_start_audio_parameters, build_start_video_parameters,
        hid::{
            ButtonState, DIGITIZER_SURFACE_MAIN_TOUCHSCREEN, IndigoHidClient, KeyboardUsage, MainKeyboardService,
            TOUCHSCREEN_STATE_CONTACT, TOUCHSCREEN_STATE_RELEASE, UniversalHidServiceClient, build_touchscreen_report,
        },
    },
};
use serde_json::{Value, json};
use std::{net::IpAddr, path::PathBuf, sync::OnceLock, time::Duration};
use tokio::{sync::mpsc, time::Instant};

type Hid = UniversalHidServiceClient<Box<dyn ReadWrite>>;
type Indigo = IndigoHidClient<Box<dyn ReadWrite>>;

/// What Device Hub sends as the controller's supported features for screen sharing.
const CLIENT_SUPPORTED_FEATURES: u64 = 140;
/// After the stream starts, backboardd needs a moment to match HID surfaces to it.
const GATE_SETTLE: Duration = Duration::from_millis(400);
/// The stream closes this long after the last input (the "viewed remotely" notice goes with it).
const GATE_IDLE: Duration = Duration::from_secs(6);
/// After the last report of an action: dtuhidd handles reports asynchronously and the userspace TCP
/// stack flushes lazily; closing earlier loses the release, which turns a tap into a press.
const FLUSH: Duration = Duration::from_millis(350);
const OPEN_WITHIN: Duration = Duration::from_secs(20);

struct Gate {
    client: DisplayServiceClient<Box<dyn ReadWrite>>,
    receivers: tokio::task::JoinSet<()>,
    last_used: Instant,
}

struct Session {
    key: (IpAddr, PathBuf),
    device: Device,
    gate: Option<Gate>,
    /// 1: this phone needs the stream for input (iOS 27+); 2: it refused one (older iOS), go without.
    gate_mode: u8,
}

type Reply = Box<dyn FnOnce(Result<Value, Failure>) + Send>;

/// The control thread: it owns the tunnel and the input gate, takes one request at a time, and
/// closes the gate once nothing used it for GATE_IDLE. CoreDevice clients are not Send, so they stay
/// on this one thread with a runtime of its own.
fn queue() -> &'static mpsc::UnboundedSender<(Value, Reply)> {
    static QUEUE: OnceLock<mpsc::UnboundedSender<(Value, Reply)>> = OnceLock::new();
    QUEUE.get_or_init(|| {
        let (tx, mut rx) = mpsc::unbounded_channel::<(Value, Reply)>();
        let spawned = std::thread::Builder::new().name("poki-control".into()).stack_size(8 << 20).spawn(move || {
            crate::pin_crypto_provider();
            let Ok(runtime) = tokio::runtime::Builder::new_current_thread().enable_all().build() else { return };
            runtime.block_on(async move {
                let mut slot: Option<Session> = None;
                loop {
                    tokio::select! {
                        message = rx.recv() => {
                            let Some((request, reply)) = message else { break };
                            reply(run(&mut slot, request).await);
                        }
                        _ = tokio::time::sleep(Duration::from_secs(1)) => {
                            if let Some(s) = slot.as_mut()
                                && s.gate.as_ref().is_some_and(|g| g.last_used.elapsed() >= GATE_IDLE)
                            {
                                close_gate(s.gate.take()).await;
                            }
                        }
                    }
                }
                if let Some(old) = slot.take() {
                    close_gate(old.gate).await;
                }
            });
        });
        if spawned.is_err() {
            // No thread: every request is answered with a failure by the dropped receiver.
        }
        tx
    })
}

/// Hands a request to the control thread; `reply` gets the one answer.
pub fn submit(request: Value, reply: Reply) {
    if let Err(mpsc::error::SendError((_, reply))) = queue().send((request, reply)) {
        reply(Err(Failure::new("the native control thread is not running").code("no_thread")));
    }
}

/// This phone's own clock: idevice's default (wall clock) gets drags through but drops most taps.
fn now_ts() -> Option<u64> {
    #[cfg(target_vendor = "apple")]
    {
        unsafe extern "C" {
            fn mach_absolute_time() -> u64;
        }
        Some(unsafe { mach_absolute_time() })
    }
    #[cfg(not(target_vendor = "apple"))]
    {
        None
    }
}

fn target(request: &Value) -> Result<(IpAddr, PathBuf, Option<String>, Option<String>), Failure> {
    let address: IpAddr = request["device_address"].as_str().unwrap_or("10.7.0.1").parse()
        .map_err(|_| Failure::new("device_address is not an IP address").code("config"))?;
    let pairing = request["pairing_file"].as_str().filter(|p| !p.is_empty())
        .ok_or_else(|| Failure::new("no pairing file").fix(crate::device::PAIRING_FIX).code("pairing"))?;
    Ok((address, PathBuf::from(pairing), request["host_name"].as_str().map(String::from), request["ddi_dir"].as_str().map(String::from)))
}

async fn open_device(address: IpAddr, pairing_file: &PathBuf, host_name: Option<&str>) -> Result<Device, Failure> {
    let mut pairing = Pairing::read(pairing_file, host_name)?;
    let device = Device::open(address, &mut pairing, OPEN_WITHIN).await?;
    if !crate::ddi::mounted(&device) {
        return Err(Failure::new("the developer disk image is not mounted, so the phone offers no input or screen services yet")
            .fix("Keep Ishoki open for a minute: it mounts the image by itself after each restart of the phone (it needs the internet once).")
            .code("ddi_missing"));
    }
    Ok(device)
}

/// The session for this target, opened when there is none, it is for another target, or `fresh`.
async fn session<'a>(slot: &'a mut Option<Session>, request: &Value, fresh: bool) -> Result<&'a mut Session, Failure> {
    let (address, pairing_file, host_name, _) = target(request)?;
    let key = (address, pairing_file.clone());
    if fresh || slot.as_ref().is_none_or(|s| s.key != key) {
        if let Some(old) = slot.take() {
            close_gate(old.gate).await;
        }
        let device = open_device(address, &pairing_file, host_name.as_deref()).await?;
        *slot = Some(Session { key, device, gate: None, gate_mode: 0 });
    }
    Ok(slot.as_mut().expect("set above"))
}

async fn start_stream(device: &mut Device) -> Result<Gate, Failure> {
    let adapter = &mut device.adapter;
    let rsd = &mut device.rsd;
    let mut client = DisplayServiceClient::connect_rsd(adapter, rsd).await
        .map_err(|e| Failure::new(format!("no display service: {e:?}")).code("no_display_service"))?;
    let audio_udp = adapter.bind_udp(0).await.map_err(|e| Failure::new(format!("bind_udp(audio): {e:?}")))?;
    let video_udp = adapter.bind_udp(0).await.map_err(|e| Failure::new(format!("bind_udp(video): {e:?}")))?;
    let (host, peer) = (adapter.host_ip().to_string(), adapter.peer_ip().to_string());
    let call_info = CallInfoBlob {
        call_id: 0,
        client_version: 1,
        device_type: "Mac17,7".into(),
        framework_version: "2205.3.1".into(),
        os_version: "25F71".into(),
        device_name: None,
        audio_device_uid: None,
    };
    let session = uuid::Uuid::new_v4();
    let call_id = || uuid::Uuid::new_v4().to_string().to_uppercase();
    // Audio first sets up the screen-sharing session; a refused audio start is not fatal, only video
    // holds the input gate open.
    if let Ok(offer) = build_screen_audio_offer(&call_id(), &call_info) {
        let _ = client.start_media_stream(build_start_audio_parameters(&host, audio_udp.local_port(), &peer, 50000, offer, CLIENT_SUPPORTED_FEATURES, session)).await;
    }
    let ssrc = uuid::Uuid::new_v4().as_u128() as u32;
    let offer = build_screen_video_offer(&call_id(), &call_info, ssrc).map_err(|e| Failure::new(format!("video offer: {e:?}")))?;
    client.start_media_stream(build_start_video_parameters(&host, video_udp.local_port(), &peer, 50001, offer, CLIENT_SUPPORTED_FEATURES, 1, session)).await
        .map_err(|e| Failure::new(format!("video startMediaStream failed: {e:?}")).code("stream_refused"))?;
    // The transport queues UDP without a bound: drain both sockets while the gate is open.
    let mut receivers = tokio::task::JoinSet::new();
    for socket in [audio_udp, video_udp] {
        receivers.spawn(async move { while socket.recv().await.is_ok() {} });
    }
    Ok(Gate { client, receivers, last_used: Instant::now() })
}

async fn close_gate(gate: Option<Gate>) {
    if let Some(mut gate) = gate {
        let _ = tokio::time::timeout(Duration::from_secs(2), gate.client.stop_media_stream()).await;
        gate.receivers.shutdown().await;
    }
}

/// Holds the input gate open for the action that follows (opening it when needed).
async fn hold_gate(s: &mut Session) -> Result<(), Failure> {
    if s.gate_mode == 2 {
        return Ok(());
    }
    if let Some(gate) = s.gate.as_mut() {
        gate.last_used = Instant::now();
        return Ok(());
    }
    match start_stream(&mut s.device).await {
        Ok(gate) => {
            s.gate = Some(gate);
            s.gate_mode = 1;
            tokio::time::sleep(GATE_SETTLE).await;
            Ok(())
        }
        // An older iOS refuses remote control (9021) and does not need the stream.
        Err(e) if s.gate_mode == 0 && e.detail.contains("9021") => {
            s.gate_mode = 2;
            Ok(())
        }
        Err(e) => Err(e),
    }
}

fn mark_used(s: &mut Session) {
    if let Some(gate) = s.gate.as_mut() {
        gate.last_used = Instant::now();
    }
}

fn coord(request: &Value, key: &str) -> Result<u16, Failure> {
    request[key].as_f64().filter(|v| (0.0..=65535.0).contains(v)).map(|v| v.round() as u16)
        .ok_or_else(|| Failure::new(format!("{key} must be 0..65535")).code("config"))
}

/// One finger's path: (x, y, ms from the start), at least two points, times not going back.
/// From "path": [{"x", "y", "t_ms"}, ...], or from x, y (a tap) and x2, y2, hold_ms, duration_ms (a drag).
fn finger_path(request: &Value) -> Result<Vec<(u16, u16, u64)>, Failure> {
    let mut points: Vec<(u16, u16, u64)> = Vec::new();
    if let Some(list) = request["path"].as_array() {
        for point in list {
            let t = point["t_ms"].as_f64().filter(|t| (0.0..=60_000.0).contains(t))
                .ok_or_else(|| Failure::new("every path point needs t_ms 0..60000").code("config"))?.round() as u64;
            if points.last().is_some_and(|last| t < last.2) {
                return Err(Failure::new("path times must not go back").code("config"));
            }
            points.push((coord(point, "x")?, coord(point, "y")?, t));
        }
        if points.len() < 2 {
            return Err(Failure::new("a path needs two points or more").code("config"));
        }
    } else {
        let (x1, y1) = (coord(request, "x")?, coord(request, "y")?);
        let (x2, y2) = match (request.get("x2"), request.get("y2")) {
            (Some(_), Some(_)) => (coord(request, "x2")?, coord(request, "y2")?),
            _ => (x1, y1),
        };
        let hold = request["hold_ms"].as_u64().unwrap_or(if (x1, y1) == (x2, y2) { 60 } else { 0 }).min(5000);
        let duration = request["duration_ms"].as_u64().unwrap_or(400).clamp(50, 5000);
        points.push((x1, y1, 0));
        if (x1, y1) == (x2, y2) {
            points.push((x1, y1, hold));
        } else {
            points.push((x1, y1, hold));
            points.push((x2, y2, hold + duration));
        }
    }
    // A press shorter than this is often not seen as a tap.
    if points.iter().all(|p| (p.0, p.1) == (points[0].0, points[0].1)) {
        let last = points.len() - 1;
        points[last].2 = points[last].2.max(60);
    }
    Ok(points)
}

async fn touch(s: &mut Session, request: &Value) -> Result<Value, Failure> {
    let points = finger_path(request)?;
    hold_gate(s).await?;
    let mut hid = Hid::connect_rsd(&mut s.device.adapter, &mut s.device.rsd).await.map_err(|e| Failure::new(format!("no HID service: {e:?}")).code("no_hid"))?;
    let (first, end) = (points[0], *points.last().expect("two points or more"));
    let result: Result<(), Failure> = async {
        let start = Instant::now();
        send_touch(&mut hid, TOUCHSCREEN_STATE_CONTACT, first.0, first.1).await?;
        for pair in points.windows(2) {
            let ((x1, y1, t1), (x2, y2, t2)) = (pair[0], pair[1]);
            if (x1, y1) == (x2, y2) || t2 <= t1 {
                tokio::time::sleep_until(start + Duration::from_millis(t2)).await;
                if (x1, y1) != (x2, y2) {
                    send_touch(&mut hid, TOUCHSCREEN_STATE_CONTACT, x2, y2).await?;
                }
                continue;
            }
            // A move every ~16 ms, on time from the start, so the speed is the one asked.
            let steps = ((t2 - t1) as u32).div_ceil(16).max(2);
            for step in 1..=steps {
                let f = step as f64 / steps as f64;
                let x = (x1 as f64 + (x2 as f64 - x1 as f64) * f).round() as u16;
                let y = (y1 as f64 + (y2 as f64 - y1 as f64) * f).round() as u16;
                tokio::time::sleep_until(start + Duration::from_millis(t1) + Duration::from_millis(t2 - t1) * step / steps).await;
                send_touch(&mut hid, TOUCHSCREEN_STATE_CONTACT, x, y).await?;
            }
        }
        Ok(())
    }
    .await;
    // The release always goes, twice (one can be dropped), even after a failed move.
    let _ = send_touch(&mut hid, TOUCHSCREEN_STATE_RELEASE, end.0, end.1).await;
    let _ = send_touch(&mut hid, TOUCHSCREEN_STATE_RELEASE, end.0, end.1).await;
    tokio::time::sleep(FLUSH).await;
    mark_used(s);
    result?;
    Ok(json!({"sent": true, "points": points.len(), "ms": end.2}))
}

async fn send_touch(hid: &mut Hid, state: u8, x: u16, y: u16) -> Result<(), Failure> {
    hid.send_report(DIGITIZER_SURFACE_MAIN_TOUCHSCREEN, build_touchscreen_report(state, x, y, now_ts()))
        .await
        .map_err(|e| Failure::new(format!("touch report: {e:?}")))
}

fn button_usage(name: &str) -> Option<(u64, u64)> {
    Some(match name.replace('_', "-").to_ascii_lowercase().as_str() {
        "home" => (0x40, 80),
        "power" | "lock" | "sleep" => (0x30, 200),
        "volume-up" => (0xe9, 80),
        "volume-down" => (0xea, 80),
        "mute" => (0xe2, 80),
        "siri" => (0xcf, 1200),
        _ => return None,
    })
}

async fn button(s: &mut Session, request: &Value) -> Result<Value, Failure> {
    let name = request["button"].as_str().unwrap_or("home");
    let (code, hold) = button_usage(name).ok_or_else(|| Failure::new(format!("unknown button {name}")).code("config"))?;
    let count = request["count"].as_u64().unwrap_or(1).clamp(1, 3);
    hold_gate(s).await?;
    let mut indigo = Indigo::connect_rsd(&mut s.device.adapter, &mut s.device.rsd).await.map_err(|e| Failure::new(format!("no indigo HID service: {e:?}")).code("no_hid"))?;
    for index in 0..count {
        if index > 0 {
            tokio::time::sleep(Duration::from_millis(150)).await;
        }
        indigo.send_button(0x0c, code, ButtonState::Down).await.map_err(|e| Failure::new(format!("button: {e:?}")))?;
        tokio::time::sleep(Duration::from_millis(hold)).await;
        indigo.send_button(0x0c, code, ButtonState::Up).await.map_err(|e| Failure::new(format!("button: {e:?}")))?;
    }
    tokio::time::sleep(FLUSH).await;
    mark_used(s);
    Ok(json!({"sent": true, "button": name}))
}

/// The US-layout key and whether it takes shift, for one character.
fn char_usage(c: char) -> Option<(u16, bool)> {
    const SHIFTED_DIGITS: &str = "!@#$%^&*()";
    const PUNCT: &[(char, char, u16)] = &[
        ('-', '_', 0x2d), ('=', '+', 0x2e), ('[', '{', 0x2f), (']', '}', 0x30), ('\\', '|', 0x31),
        (';', ':', 0x33), ('\'', '"', 0x34), ('`', '~', 0x35), (',', '<', 0x36), ('.', '>', 0x37), ('/', '?', 0x38),
    ];
    Some(match c {
        'a'..='z' => (4 + (c as u16 - 'a' as u16), false),
        'A'..='Z' => (4 + (c as u16 - 'A' as u16), true),
        '1'..='9' => (0x1e + (c as u16 - '1' as u16), false),
        '0' => (0x27, false),
        '\n' => (0x28, false),
        '\u{8}' => (0x2a, false),
        '\t' => (0x2b, false),
        '\u{1b}' => (0x29, false),
        ' ' => (0x2c, false),
        _ => {
            if let Some(i) = SHIFTED_DIGITS.find(c) {
                return Some((0x1e + i as u16, true));
            }
            let &(plain, _, usage) = PUNCT.iter().find(|(p, s, _)| *p == c || *s == c)?;
            (usage, c != plain)
        }
    })
}

/// Whether `text` can be typed key by key (US layout); anything else goes through paste in the app.
pub fn typeable(text: &str) -> bool {
    text.chars().all(|c| char_usage(c).is_some())
}

async fn type_text(s: &mut Session, request: &Value) -> Result<Value, Failure> {
    let text = request["text"].as_str().unwrap_or("");
    if !typeable(text) {
        return Err(Failure::new("the text has characters a US keyboard cannot type").code("not_typeable"));
    }
    let gap = Duration::from_millis(request["key_ms"].as_u64().unwrap_or(12).clamp(4, 200));
    hold_gate(s).await?;
    let mut hid = Hid::connect_rsd(&mut s.device.adapter, &mut s.device.rsd).await.map_err(|e| Failure::new(format!("no HID service: {e:?}")).code("no_hid"))?;
    let mut keyboard: MainKeyboardService = hid.create_main_keyboard().await.map_err(|e| Failure::new(format!("keyboard: {e:?}")).code("no_keyboard"))?;
    tokio::time::sleep(Duration::from_millis(150)).await;
    let shift = KeyboardUsage::new(0xe1).map_err(|e| Failure::new(format!("{e:?}")))?;
    let result: Result<(), Failure> = async {
        for c in text.chars() {
            let (usage, shifted) = char_usage(c).expect("checked above");
            let key = KeyboardUsage::new(usage).map_err(|e| Failure::new(format!("{e:?}")))?;
            if shifted {
                hid.main_keyboard_key_down(&mut keyboard, shift).await.map_err(|e| Failure::new(format!("key: {e:?}")))?;
            }
            hid.main_keyboard_key_down(&mut keyboard, key).await.map_err(|e| Failure::new(format!("key: {e:?}")))?;
            tokio::time::sleep(gap).await;
            hid.main_keyboard_key_up(&mut keyboard, key).await.map_err(|e| Failure::new(format!("key: {e:?}")))?;
            if shifted {
                hid.main_keyboard_key_up(&mut keyboard, shift).await.map_err(|e| Failure::new(format!("key: {e:?}")))?;
            }
            tokio::time::sleep(gap).await;
        }
        Ok(())
    }
    .await;
    let _ = hid.set_main_keyboard_usages(&mut keyboard, []).await;
    tokio::time::sleep(FLUSH).await;
    let _ = hid.remove_main_keyboard(&mut keyboard).await;
    mark_used(s);
    result?;
    Ok(json!({"sent": true, "characters": text.chars().count()}))
}

async fn screenshot(s: &mut Session) -> Result<Value, Failure> {
    use base64::Engine as _;
    let adapter = &mut s.device.adapter;
    let rsd = &mut s.device.rsd;
    let mut dvt = idevice::dvt::remote_server::RemoteServerClient::connect_rsd(adapter, rsd).await
        .map_err(|e| Failure::new(format!("no DVT service: {e:?}")).code("no_dvt"))?;
    dvt.read_message(0).await.map_err(|e| Failure::new(format!("DVT: {e:?}")))?;
    let mut shot = idevice::dvt::screenshot::ScreenshotClient::new(&mut dvt).await.map_err(|e| Failure::new(format!("screenshot: {e:?}")))?;
    let png = shot.take_screenshot().await.map_err(|e| Failure::new(format!("screenshot: {e:?}")))?;
    Ok(json!({"png_base64": base64::engine::general_purpose::STANDARD.encode(&png), "bytes": png.len()}))
}

async fn launch(s: &mut Session, request: &Value) -> Result<Value, Failure> {
    let bundle = request["bundle_id"].as_str().filter(|b| !b.is_empty()).ok_or_else(|| Failure::new("no bundle_id").code("config"))?;
    let fresh = request["terminate_existing"].as_bool().unwrap_or(false);
    let mut apps = AppServiceClient::<Box<dyn ReadWrite>>::connect_rsd(&mut s.device.adapter, &mut s.device.rsd).await.map_err(|e| Failure::new(format!("no app service: {e:?}")).code("no_app_service"))?;
    let response = apps.launch_application(bundle, &[], fresh, false, None, None, None).await
        .map_err(|e| Failure::new(format!("launch {bundle}: {e:?}")).code("launch_failed"))?;
    if response.pid == 0 {
        return Err(Failure::new(format!("launch {bundle}: the phone returned no process")).code("launch_failed"));
    }
    Ok(json!({"launched": true, "bundle_id": bundle, "pid": response.pid}))
}

/// What this phone offers for native control, without sending any input.
async fn probe(s: &mut Session) -> Result<Value, Failure> {
    let names: Vec<&String> = s.device.rsd.services.keys().collect();
    let has = |needle: &str| names.iter().any(|n| n.contains(needle));
    Ok(json!({
        "hid": has("hid.universalhidservice"),
        "indigo": has("hid.indigo"),
        "display_service": has("coredevice.displayservice"),
        "app_service": has("coredevice.appservice"),
        "dvt": has("instruments") || has("dtservicehub"),
        "screen_capture": has("screencaptureservice"),
        "services": names.len(),
    }))
}

/// One request: {"op": "probe" | "tap" | "drag" | "button" | "type" | "screenshot" | "launch" |
/// "close", "device_address", "pairing_file", "host_name", ...}. A failure on a kept tunnel is tried
/// once more on a fresh one, except for input that may already have reached the phone.
async fn run(slot: &mut Option<Session>, request: Value) -> Result<Value, Failure> {
    let op = request["op"].as_str().unwrap_or("").to_string();
    if op == "close" {
        if let Some(old) = slot.take() {
            close_gate(old.gate).await;
        }
        return Ok(json!({"closed": true}));
    }
    for attempt in 0..2 {
        let s = session(slot, &request, attempt > 0).await?;
        let result = match op.as_str() {
            "probe" => probe(s).await,
            "tap" | "drag" | "touch" | "path" => touch(s, &request).await,
            "button" => button(s, &request).await,
            "type" => type_text(s, &request).await,
            "screenshot" => screenshot(s).await,
            "launch" => launch(s, &request).await,
            other => return Err(Failure::new(format!("unknown control request \"{other}\"")).code("config")),
        };
        match result {
            Ok(value) => return Ok(value),
            // Opening a service failed: nothing reached the phone, so a fresh tunnel may try again.
            Err(e) if attempt == 0 && e.code.is_some_and(|c| c.starts_with("no_")) && !e.detail.contains("ServiceNotFound") => {
                if let Some(old) = slot.take() {
                    close_gate(old.gate).await;
                }
                continue;
            }
            Err(e) => return Err(e),
        }
    }
    Err(Failure::new("native control failed twice").code("failed"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn types_ascii_and_refuses_the_rest() {
        assert!(typeable("Hello, World! 123 @#$\n"));
        assert!(!typeable("café"));
        assert!(!typeable("你好"));
        assert_eq!(char_usage('a'), Some((4, false)));
        assert_eq!(char_usage('A'), Some((4, true)));
        assert_eq!(char_usage('?'), Some((0x38, true)));
        assert_eq!(char_usage('\u{8}'), Some((0x2a, false)));
    }

    #[test]
    fn knows_the_buttons() {
        assert_eq!(button_usage("home"), Some((0x40, 80)));
        assert_eq!(button_usage("volume_up"), Some((0xe9, 80)));
        assert_eq!(button_usage("lock"), Some((0x30, 200)));
        assert_eq!(button_usage("nope"), None);
    }

    #[test]
    fn coordinates_are_checked() {
        assert_eq!(coord(&json!({"x": 32767.6}), "x").unwrap(), 32768);
        assert!(coord(&json!({"x": -1}), "x").is_err());
        assert!(coord(&json!({"x": 70000}), "x").is_err());
        assert!(coord(&json!({}), "x").is_err());
    }

    #[test]
    fn finger_paths() {
        let tap = finger_path(&json!({"x": 100, "y": 200})).unwrap();
        assert_eq!(tap, vec![(100, 200, 0), (100, 200, 60)]);
        let drag = finger_path(&json!({"x": 0, "y": 0, "x2": 10, "y2": 20, "hold_ms": 100, "duration_ms": 300})).unwrap();
        assert_eq!(drag, vec![(0, 0, 0), (0, 0, 100), (10, 20, 400)]);
        let short = finger_path(&json!({"path": [{"x": 5, "y": 5, "t_ms": 0}, {"x": 5, "y": 5, "t_ms": 50}]})).unwrap();
        assert_eq!(short[1].2, 60);
        assert!(finger_path(&json!({"path": [{"x": 5, "y": 5, "t_ms": 10}, {"x": 6, "y": 6, "t_ms": 5}]})).is_err());
        assert!(finger_path(&json!({"path": [{"x": 5, "y": 5, "t_ms": 0}]})).is_err());
    }

    #[test]
    fn a_request_needs_a_pairing_file() {
        assert!(target(&json!({"device_address": "10.7.0.1"})).is_err());
        assert!(target(&json!({"device_address": "nope", "pairing_file": "/x"})).is_err());
        let (address, file, _, _) = target(&json!({"pairing_file": "/x"})).unwrap();
        assert_eq!(address.to_string(), "10.7.0.1");
        assert_eq!(file, PathBuf::from("/x"));
    }
}
