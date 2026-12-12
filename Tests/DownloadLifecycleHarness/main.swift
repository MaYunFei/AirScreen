import AppKit
let url = URL(string: CommandLine.arguments[1])!
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let executable = URL(fileURLWithPath: CommandLine.arguments[3])
let mode = CommandLine.arguments[4]
let job = DownloadJob(destination: destination, lease: nil)
let started = Date()
let task = Task {
    do {
        if mode == "process-cancel" {
            let child = Process(); child.executableURL = URL(fileURLWithPath: "/bin/sleep"); child.arguments = ["30"]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { job.pause(); precondition(job.isPaused) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { job.cancel() }
            try await job.run(child)
            fatalError("cancelled process completed successfully")
        }
        let plan = try await MediaDownload.inspect(url)
        if mode == "before" {
            job.pause()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                precondition(!FileManager.default.fileExists(atPath: destination.path))
                precondition(job.isPaused); job.resume()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { job.pause(); precondition(job.isPaused) }
            if mode == "cancel-paused" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { job.cancel() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    let received = job.progress.bytes
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        precondition(job.isPaused)
                        precondition(job.progress.bytes == received, "download progress changed while paused")
                        precondition(!FileManager.default.fileExists(atPath: destination.path))
                        job.resume()
                    }
                }
            }
        }
        try await MediaDownload.save(plan, to: destination, executable: executable, job: job)
        precondition(mode != "cancel-paused")
        precondition(Date().timeIntervalSince(started) >= 0.7)
        print("PASS pause/resume \(mode)"); exit(0)
    } catch {
        if (mode == "cancel-paused" || mode == "process-cancel") && job.isCancelled {
            precondition(Date().timeIntervalSince(started) < 5)
            print("PASS cancellation of paused \(mode)"); exit(0)
        }
        fputs("FAIL \(error)\n", stderr); exit(1)
    }
}
dispatchMain()
