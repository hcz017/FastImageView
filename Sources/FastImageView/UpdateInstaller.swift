import AppKit
import FastImageViewCore

/// 真实安装器：解压、校验，再写一个辅助脚本，等当前进程退出后替换 App 并重新打开。
final class SystemUpdateInstaller: UpdateInstalling {
    func prepare(zipURL: URL, release: UpdateRelease) async throws -> PreparedUpdate {
        let fileManager = FileManager.default
        let destination = Bundle.main.bundleURL
        guard destination.pathExtension.lowercased() == "app" else {
            throw UpdateError.devMode
        }

        let workingDirectory = zipURL.deletingLastPathComponent()
        let extracted = workingDirectory.appendingPathComponent("extracted", isDirectory: true)
        do {
            try? fileManager.removeItem(at: extracted)
            try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
            try await CommandRunner.run("/usr/bin/ditto", ["-x", "-k", zipURL.path, extracted.path])
        } catch {
            throw UpdateError.verificationFailed
        }

        guard let appURL = try findApp(in: extracted) else {
            throw UpdateError.verificationFailed
        }
        try verifyVersion(of: appURL, equals: release.version)
        do {
            try await CommandRunner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path])
        } catch {
            throw UpdateError.verificationFailed
        }

        return PreparedUpdate(
            appURL: appURL,
            workingDirectory: workingDirectory,
            destinationURL: destination,
            version: release.version
        )
    }

    func installAndRelaunch(_ prepared: PreparedUpdate) async throws {
        let fileManager = FileManager.default
        let destination = prepared.destinationURL
        let parent = destination.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path) else {
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([prepared.appURL])
            }
            throw UpdateError.destinationNotWritable
        }

        let stage = parent.appendingPathComponent(".FastImageView.app.new", isDirectory: true)
        let backup = parent.appendingPathComponent(".FastImageView.app.old", isDirectory: true)
        let scriptURL = fileManager.temporaryDirectory
            .appendingPathComponent("FastImageView-update-\(UUID().uuidString).sh")
        let script = Self.script(
            pid: ProcessInfo.processInfo.processIdentifier,
            destination: destination.path,
            stage: stage.path,
            backup: backup.path,
            source: prepared.appURL.path,
            cleanup: prepared.workingDirectory.path
        )

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            throw UpdateError.installFailed
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]
        do {
            try process.run()
        } catch {
            throw UpdateError.installFailed
        }

        await MainActor.run {
            // 更新面板是模态 sheet，AppKit 默认会阻止应用退出，导致辅助脚本一直等待。
            // 安装阶段必须退出当前进程，这里显式放开限制。
            for window in NSApp.windows {
                window.preventsApplicationTerminationWhenModal = false
            }
            NSApp.terminate(nil)
        }
    }

    private func findApp(in directory: URL) throws -> URL? {
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let apps = contents.filter { $0.pathExtension.lowercased() == "app" }
        return apps.first { $0.lastPathComponent == "FastImageView.app" } ?? apps.first
    }

    private func verifyVersion(of appURL: URL, equals expected: AppVersion) throws {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let dictionary = NSDictionary(contentsOf: plist),
              let raw = dictionary["CFBundleShortVersionString"] as? String,
              let version = AppVersion(raw),
              version == expected else {
            throw UpdateError.verificationFailed
        }
    }

    private static func script(
        pid: Int32,
        destination: String,
        stage: String,
        backup: String,
        source: String,
        cleanup: String
    ) -> String {
        """
        #!/bin/bash
        PID=\(pid)
        DEST=\(shellQuote(destination))
        STAGE=\(shellQuote(stage))
        OLD=\(shellQuote(backup))
        SOURCE=\(shellQuote(source))
        CLEANUP=\(shellQuote(cleanup))

        # 等待当前 App 退出。模态 sheet 可能拦住退出，最多等 10 秒后强制结束，
        # 避免更新脚本无限等待。
        WAITED=0
        while /bin/kill -0 "$PID" 2>/dev/null; do
          sleep 0.3
          WAITED=$((WAITED + 1))
          if [ "$WAITED" -ge 34 ]; then
            /bin/kill -9 "$PID" 2>/dev/null || true
            break
          fi
        done
        /bin/rm -rf "$STAGE" "$OLD"
        if /usr/bin/ditto "$SOURCE" "$STAGE"; then
          if /bin/mv "$DEST" "$OLD"; then
            if /bin/mv "$STAGE" "$DEST"; then
              /bin/rm -rf "$OLD"
              /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
              /usr/bin/open "$DEST"
            else
              /bin/mv "$OLD" "$DEST" 2>/dev/null || true
            fi
          else
            /bin/rm -rf "$STAGE"
          fi
        else
          /bin/rm -rf "$STAGE"
        fi
        /bin/rm -rf "$CLEANUP"
        /bin/rm -f "$0"
        """
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private enum CommandRunner {
    static func run(_ executable: String, _ arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: UpdateError.installFailed)
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

@MainActor
extension UpdateCoordinator {
    /// 组装真实依赖。`swift run` 启动时没有 app bundle，只支持提示。
    static func live() -> UpdateCoordinator {
        let versionText = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let version = versionText.flatMap(AppVersion.init) ?? AppVersion("0.0.0")!
        let installSupported = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
        return UpdateCoordinator(
            fetching: GitHubReleaseClient(userAgent: "FastImageView/\(version.description)"),
            downloader: URLSessionUpdateDownloader(),
            installer: SystemUpdateInstaller(),
            currentVersion: version,
            installSupported: installSupported,
            defaults: .standard
        )
    }
}
