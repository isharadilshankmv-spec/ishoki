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
    @MainActor
    static func target(_ app: AppModel?) -> [String: Any]? {
        guard let path = app?.pairingPath, !path.isEmpty else { return nil }
        return ["device_address": "10.7.0.1", "pairing_file": path, "host_name": "Poki"]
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

    /// Each step's outcome, one line each: what the phone offers, a screenshot, Home, a screenshot after.
    /// Only Home is pressed: nothing is opened, typed or changed.
    @MainActor
    static func selfTest(app: AppModel?) async -> [String] {
        guard let target = target(app) else {
            return ["native control: no pairing file yet (finish Setup › Pairing first)"]
        }
        var lines: [String] = []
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
        let services = await step("probe", ["op": "probe"]) { v in
            ["hid", "indigo", "display_service", "app_service", "dvt", "screen_capture"]
                .map { "\($0)=\((v[$0] as? Bool) == true ? "yes" : "no")" }.joined(separator: " ") + " services=\(v["services"] ?? "?")"
        }
        guard services else { return lines }
        _ = await step("screenshot", ["op": "screenshot"]) { v in "\(v["bytes"] ?? 0) bytes" }
        _ = await step("home button", ["op": "button", "button": "home"]) { _ in "sent" }
        try? await Task.sleep(for: .milliseconds(800))
        _ = await step("screenshot after Home", ["op": "screenshot"]) { v in "\(v["bytes"] ?? 0) bytes" }
        AppLog.shared.add("native", "self-test: " + lines.map { String($0.prefix(4)).trimmingCharacters(in: .whitespaces) }.joined(separator: ","))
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
              ["probe", "tap", "drag", "button", "type", "launch", "screenshot", "close"].contains(op) else {
            return "FAIL give {\"op\": \"probe|tap|drag|button|type|launch|screenshot|close\", ...}"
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
