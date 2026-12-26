import Foundation
import UIKit

/// Native control through the C ABI (native/launcher/src/control.rs): the phone drives itself through
/// CoreDevice HID, DVT screenshots and AppService on the launcher's own loopback tunnel, with no XCTest
/// session, so no UI Automation switch, passcode or "opening the automation session" (26 Dec 2026).
enum NativeControl {
    struct Failure: LocalizedError {
        let message: String
        let fix: String?
        let code: String
        var errorDescription: String? { message }
    }

    private final class Box: @unchecked Sendable {
        var continuation: CheckedContinuation<Data, Error>?
        init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    }

    /// The tunnel target the launcher opens: the phone's own loopback address and its pairing file.
    /// The pairing file is looked for even when a computer prepared the phone (AppModel.pairingPath
    /// then says none), and the address is the one the self-test found answering (10.7.0.1 otherwise).
    @MainActor
    static func target(_ app: AppModel?) -> [String: Any]? {
        guard app != nil, let path = NativeInput.pairingPath() else { return nil }
        return ["device_address": NativeInput.address, "pairing_file": path, "host_name": "Poki"]
    }

    /// Runs one request ("op" plus its fields) and returns the result's value.
    @MainActor
    static func call(_ request: [String: Any]) async throws -> [String: Any] {
        let json = try JSONSerialization.data(withJSONObject: request)
        let answer = try await send(json)
        return (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] ?? [:]
    }

    /// The request's JSON to the launcher; the result's value as JSON back.
    private static func send(_ json: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            let box = Unmanaged.passRetained(Box(c))
            let rc = String(decoding: json, as: UTF8.self).withCString { text in
                poki_control_call(text, { context, event in
                    guard let context, let event else { return }
                    let unmanaged = Unmanaged<Box>.fromOpaque(context)
                    let box = unmanaged.takeUnretainedValue()
                    let data = Data(bytes: event, count: strlen(event))
                    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          object["event"] as? String == "result" else { return }
                    if object["ok"] as? Bool == true {
                        let value = (try? JSONSerialization.data(withJSONObject: object["value"] as? [String: Any] ?? [:])) ?? Data("{}".utf8)
                        box.continuation?.resume(returning: value)
                    } else {
                        box.continuation?.resume(throwing: Failure(
                            message: object["error"] as? String ?? "Native control failed.",
                            fix: object["fix"] as? String,
                            code: object["code"] as? String ?? "failed"
                        ))
                    }
                    box.continuation = nil
                    unmanaged.release()
                }, box.toOpaque())
            }
            if rc != 0 {
                box.takeUnretainedValue().continuation = nil
                box.release()
                c.resume(throwing: Failure(message: "The launcher did not take the request.", fix: nil, code: "config"))
            }
        }
    }

    // MARK: - Self-test for the owner (Web Control task "ishoki:native-test")

    /// Each step's outcome, one line each. First what native control needs (a pairing file, and a way
    /// for the phone to reach its own remote pairing service: 10.7.0.1 through a loopback, its own
    /// Tailscale or Wi-Fi address), then what the phone offers, a screenshot, Home, a screenshot after.
    /// Only Home is pressed: nothing is opened, typed or changed.
    @MainActor
    static func selfTest(app: AppModel?) async -> [String] {
        guard app != nil else { return ["native control: no pairing file yet (no app)"] }
        var lines: [String] = []
        let storage = PokiStorage.live
        let files = [storage.phonePairingFileURL, storage.pairingFileURL].map { url in
            "\(url.lastPathComponent)=\(FileManager.default.fileExists(atPath: url.path) ? "yes" : "no")"
        }
        let pairing = NativeInput.pairingPath()
        lines.append("\(pairing == nil ? "FAIL" : "ok  ") pairing file: \(files.joined(separator: " "))\(pairing == nil ? " | no pairing file in Ishoki's container" : "")")
        let addresses = localAddresses().filter { $0.family == AF_INET && $0.interface != "lo0" }
        lines.append("info addresses: " + (addresses.isEmpty ? "none" : addresses.map { "\($0.interface) \($0.address)" }.joined(separator: ", ")))
        let bonjour = await RemotePairingBrowser.ports()
        let ports = Array(Set([RemotePairingPort.current] + bonjour.ports)).sorted()
        lines.append("info remote pairing ports: Bonjour \(bonjour.ports.isEmpty ? "none" : bonjour.ports.map(String.init).joined(separator: ","))\(bonjour.problem.map { " (\($0))" } ?? ""); trying \(ports.map(String.init).joined(separator: ","))")
        // 10.7.0.1 is reflected by a loopback VPN or proxy; Tailscale's own address (100.64/10) may
        // come back through its tunnel; Wi-Fi's own address normally stays on lo0, which iOS refuses.
        var hosts = ["10.7.0.1"]
        hosts += addresses.filter { $0.address.hasPrefix("100.") }.map(\.address)
        hosts += addresses.filter { $0.interface == "en0" }.map(\.address)
        // (address, remote pairing port) pairs worth trying: the pairing service answers there, or
        // lockdown (62078) does, which a lockdown pairing record uses instead.
        var candidates: [(host: String, port: UInt16)] = []
        for host in hosts {
            var answered: UInt16?
            for port in ports {
                let result = await probe(label: "native", host: host, port: port, timeout: 2)
                lines.append("info \(host):\(port) \(result.outcome) (\(result.milliseconds) ms)")
                if result.outcome == "connected", answered == nil { answered = port }
            }
            let lockdown = await probe(label: "native", host: host, port: 62078, timeout: 2)
            lines.append("info \(host):62078 (lockdown) \(lockdown.outcome) (\(lockdown.milliseconds) ms)")
            if answered != nil || lockdown.outcome == "connected" { candidates.append((host, answered ?? RemotePairingPort.current)) }
        }
        guard !candidates.isEmpty else {
            lines.append("FAIL no address reaches this phone's own pairing service or lockdown: native control needs a loopback (Ishoki's Local Connection or a proxy app routing 10.7.0.1) or Tailscale reflecting the phone's own address")
            return lines
        }
        guard let pairing else { return lines }
        var target: [String: Any] = [:]
        // The tunnel is opened on each candidate until one works (a fresh one each time).
        for candidate in candidates {
            let started = Date()
            let request: [String: Any] = ["op": "probe", "device_address": candidate.host, "pairing_file": pairing, "host_name": "Poki"]
            RemotePairingPort.use(candidate.port)
            _ = try? await call(["op": "close", "pairing_file": pairing])
            do {
                let v = try await call(request)
                let offers = ["hid", "indigo", "display_service", "app_service", "dvt", "screen_capture"]
                    .map { "\($0)=\((v[$0] as? Bool) == true ? "yes" : "no")" }.joined(separator: " ")
                lines.append("ok   tunnel through \(candidate.host) (\(Int(Date().timeIntervalSince(started) * 1000)) ms): \(offers) services=\(v["services"] ?? "?")")
                target = ["device_address": candidate.host, "pairing_file": pairing, "host_name": "Poki"]
                NativeInput.address = candidate.host
                break
            } catch let failure as Failure {
                lines.append("FAIL tunnel through \(candidate.host) (\(Int(Date().timeIntervalSince(started) * 1000)) ms): [\(failure.code)] \(failure.message.prefix(300))")
            } catch {
                lines.append("FAIL tunnel through \(candidate.host): \(error.localizedDescription)")
            }
        }
        guard !target.isEmpty else { return lines }
        func step(_ name: String, _ request: [String: Any], summary: ([String: Any]) -> String) async -> Bool {
            let started = Date()
            do {
                let value = try await call(target.merging(request) { _, new in new })
                lines.append("ok   \(name) (\(Int(Date().timeIntervalSince(started) * 1000)) ms): \(summary(value))")
                return true
            } catch let failure as Failure {
                lines.append("FAIL \(name) (\(Int(Date().timeIntervalSince(started) * 1000)) ms): [\(failure.code)] \(failure.message)\(failure.fix.map { " | fix: \($0)" } ?? "")")
                return false
            } catch {
                lines.append("FAIL \(name): \(error.localizedDescription)")
                return false
            }
        }
        _ = await step("screenshot", ["op": "screenshot"]) { v in "\(v["bytes"] ?? 0) bytes" }
        _ = await step("home button", ["op": "button", "button": "home"]) { _ in "sent" }
        try? await Task.sleep(for: .milliseconds(800))
        _ = await step("screenshot after Home", ["op": "screenshot"]) { v in "\(v["bytes"] ?? 0) bytes" }
        AppLog.shared.add("native", "self-test: " + lines.filter { !$0.hasPrefix("info") }.map { String($0.prefix(4)).trimmingCharacters(in: .whitespaces) }.joined(separator: ","))
        return lines
    }

    /// One owner request from Web Control ("ishoki:native {json}"): tap, drag, button, type, launch,
    /// screenshot or probe, for testing each function on the real phone. The screenshot's picture is
    /// left out of the answer (only its size).
    @MainActor
    static func ownerRequest(_ json: String, app: AppModel?) async -> String {
        guard let target = target(app) else { return "FAIL no pairing file yet" }
        guard let data = json.data(using: .utf8),
              let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let op = request["op"] as? String,
              ["probe", "tap", "drag", "button", "type", "launch", "screenshot", "close", "input"].contains(op) else {
            return "FAIL give {\"op\": \"probe|tap|drag|button|type|launch|screenshot|close|input\", ...}"
        }
        // {"op": "input", "on": true|false}: the agent's own actions go through native control (or not).
        if op == "input" {
            if let on = request["on"] as? Bool { NativeInput.set(on) }
            AppLog.shared.add("native", "agent actions through native control: \(NativeInput.on ? "on" : "off")")
            return "ok input: agent actions through native control are \(NativeInput.on ? "on" : "off") (address \(NativeInput.address))"
        }
        var full = target.merging(request) { _, new in new }
        // Points are accepted too ("px", "py", "px2", "py2"), turned into the 0...65535 the launcher takes.
        for (from, to) in [("px", "x"), ("py", "y"), ("px2", "x2"), ("py2", "y2")] {
            guard let value = request[from] as? Double else { continue }
            let size = UIScreen.main.bounds.size
            let extent = to.hasPrefix("x") ? size.width : size.height
            full[to] = max(0, min(1, value / max(extent, 1))) * 65535
            full.removeValue(forKey: from)
        }
        do {
            var value = try await call(full)
            value.removeValue(forKey: "png_base64")
            AppLog.shared.add("native", "owner request \(op): ok")
            let text = (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "ok \(op): \(text)"
        } catch let failure as Failure {
            AppLog.shared.add("native", "owner request \(op): failed [\(failure.code)]")
            return "FAIL \(op): [\(failure.code)] \(failure.message)\(failure.fix.map { " | fix: \($0)" } ?? "")"
        } catch {
            return "FAIL \(op): \(error.localizedDescription)"
        }
    }
}

/// The switch that sends the agent's own actions (taps, drags, typing, buttons, opening apps) through
/// native control instead of XCTest (InProcessWDA's routes ask it first). Off until the owner turns it
/// on (Web Control "ishoki:native {\"op\": \"input\", \"on\": true}") after the self-test passed on
/// this phone. When native control cannot send (no service, no tunnel, text a US keyboard cannot
/// type, Split View, landscape), the action goes through XCTest as before.
enum NativeInput {
    static let key = "nativeControl.input"
    static var on: Bool { UserDefaults.standard.bool(forKey: key) }
    /// Where this phone's remote pairing service answered in the last self-test.
    static var address: String {
        get { UserDefaults.standard.string(forKey: "nativeControl.address") ?? "10.7.0.1" }
        set { UserDefaults.standard.set(newValue, forKey: "nativeControl.address") }
    }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }

    /// Whether a failure means nothing reached the phone (so XCTest may send it instead).
    static func notSent(_ code: String) -> Bool {
        code.hasPrefix("no_") || ["config", "ddi_missing", "pairing", "stream_refused", "not_typeable", "timeout"].contains(code)
    }

    /// The pairing file the launcher opens its tunnel with, as AppModel.pairingPath finds it.
    static func pairingPath() -> String? {
        // Also when a computer prepared the phone (AppModel.pairingPath says none then): the file Poki
        // Setup left in the container opens the tunnel just the same.
        let storage = PokiStorage.live
        for url in [storage.phonePairingFileURL, storage.pairingFileURL] where FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        return nil
    }

    enum Outcome {
        case sent([String: Any])
        /// Nothing reached the phone: send it the old way.
        case fallBack(String)
        /// It may have reached the phone and failed on the way: not sent again.
        case failed(String)
    }

    /// One request, answered on this (non-main) thread: the WDA lane is a serial worker queue.
    static func perform(_ request: [String: Any], timeout: TimeInterval = 20) -> Outcome {
        guard on else { return .fallBack("off") }
        guard let pairing = pairingPath() else { return .fallBack("no pairing file") }
        var full = request
        full["device_address"] = address
        full["pairing_file"] = pairing
        full["host_name"] = "Poki"
        guard let json = try? JSONSerialization.data(withJSONObject: full) else { return .fallBack("unreadable request") }
        final class Slot: @unchecked Sendable {
            let done = DispatchSemaphore(value: 0)
            var event: [String: Any]?
        }
        let slot = Slot()
        let box = Unmanaged.passRetained(slot)
        let rc = String(decoding: json, as: UTF8.self).withCString { text in
            poki_control_call(text, { context, event in
                guard let context, let event else { return }
                let unmanaged = Unmanaged<Slot>.fromOpaque(context)
                let slot = unmanaged.takeUnretainedValue()
                let data = Data(bytes: event, count: strlen(event))
                guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      object["event"] as? String == "result" else { return }
                slot.event = object
                slot.done.signal()
                unmanaged.release()
            }, box.toOpaque())
        }
        guard rc == 0 else {
            box.release()
            return .fallBack("the launcher did not take the request")
        }
        // On a timeout the slot stays retained until the late answer comes (the callback releases it).
        guard slot.done.wait(timeout: .now() + timeout) == .success, let event = slot.event else {
            return .failed("native control did not answer in \(Int(timeout)) s")
        }
        if event["ok"] as? Bool == true { return .sent(event["value"] as? [String: Any] ?? [:]) }
        let code = event["code"] as? String ?? "failed"
        let message = "[\(code)] \(event["error"] as? String ?? "native control failed")"
        return notSent(code) ? .fallBack(message) : .failed(message)
    }

    /// 0...65535 of the portrait screen, from upright points on a screen of `size` points.
    static func fixed(_ point: CGPoint, in size: CGSize) -> (x: Double, y: Double) {
        (max(0, min(1, point.x / max(size.width, 1))) * 65535, max(0, min(1, point.y / max(size.height, 1))) * 65535)
    }

    /// One finger's path for the launcher, or nil when it is not one finger.
    static func path(_ fingers: [[(CGPoint, Double)]], screen: CGSize) -> [[String: Any]]? {
        guard fingers.count == 1, let finger = fingers.first, finger.count >= 2 else { return nil }
        return finger.map { point, offset in
            let p = fixed(point, in: screen)
            return ["x": p.x, "y": p.y, "t_ms": max(0, offset * 1000)]
        }
    }

    /// Records one native action in the app log, so the doctor and the owner's tests see which path ran.
    static func log(_ what: String, _ outcome: Outcome) {
        let line: String
        switch outcome {
        case .sent: line = "\(what): sent natively"
        case .fallBack(let why): line = why == "off" ? "" : "\(what): through XCTest (\(why))"
        case .failed(let why): line = "\(what): native failed \(why)"
        }
        guard !line.isEmpty else { return }
        Task { @MainActor in AppLog.shared.add("native", line) }
    }
}
