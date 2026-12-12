import AppKit
let input = URL(string: CommandLine.arguments[1])!
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let executable = URL(fileURLWithPath: CommandLine.arguments[3])
let task = Task {
    do {
        let plan = try await MediaDownload.inspect(input)
        if CommandLine.arguments.contains("--reject") { fputs("Expected rejection\n", stderr); exit(2) }
        let job = DownloadJob(destination: destination, lease: nil)
        if CommandLine.arguments.contains("--cancel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { task.cancel(); job.cancel() }
        }
        try await MediaDownload.save(plan, to: destination, executable: executable, job: job)
        if CommandLine.arguments.contains("--save-fail") || CommandLine.arguments.contains("--cancel") { exit(2) }
        print("PASS saved \(destination.lastPathComponent)")
        exit(0)
    } catch {
        if CommandLine.arguments.contains("--reject") || CommandLine.arguments.contains("--save-fail") || CommandLine.arguments.contains("--cancel") { print("PASS rejected: \(error.localizedDescription)"); exit(0) }
        fputs("\(error)\n", stderr); exit(1)
    }
}
dispatchMain()
