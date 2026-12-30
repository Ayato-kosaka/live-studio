import Foundation
import LiveCore
import LiveCoreTesting

// 仕様6章の負荷を実時間で流し、結果を Markdown で標準出力に出す。1つでも不合格なら 1 で終わる。
//
//   swift run -c release chat-load viewers-10k.json burst-1000.json
//
// `--socket` を付けると、URLSession を通さずに読む（窓口そのものの負荷を見るため）。
// `--day` は、24時間ぶんを時計だけ速めて流し、1時間ごとのメモリを出す。
// 負荷を出す側は、測る側のメモリと CPU に混ざらないように、同じプログラムを別のプロセスで動かす（`--serve`）。

private func read(_ name: String) throws -> ChatLoad {
    try ChatLoad.read(Data(contentsOf: TestData.root.appendingPathComponent("load/\(name)")))
}

/// 接続先を1行で書き、標準入力で最初の投稿の時刻を受け取る。測る側が標準入力を閉じるまで、答え続ける。
private func serve(_ name: String) throws {
    let server = try ChatLoadServer(read(name))
    try FileHandle.standardOutput.write(contentsOf: Data("\(server.origin)\n".utf8))
    guard let line = readLine(), let startMs = Int64(line) else { return }
    server.start(atMs: startMs)
    while readLine() != nil {}
}

private func measure(_ name: String, usesURLSession: Bool) async throws -> ChatLoadResult {
    let load = try read(name)
    let (input, output) = (Pipe(), Pipe())
    let child = Process()
    child.executableURL = Bundle.main.executableURL
    child.arguments = ["--serve", name]
    child.standardInput = input
    child.standardOutput = output
    try child.run()
    defer {
        try? input.fileHandleForWriting.close()
        child.waitUntilExit()
    }
    let origin = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let run = ChatLoadRun(load: load, sampleEverySeconds: load.totalSeconds >= 300 ? 30 : 10, usesURLSession: usesURLSession)
    return try await run.run(origin: origin) { startMs in
        try input.fileHandleForWriting.write(contentsOf: Data("\(startMs)\n".utf8))
    }
}

private func day() -> Bool {
    print("| 時間 | 届いた累計 | 使っているメモリ（MB） | RSS（MB） |\n|---:|---:|---:|---:|")
    let result = ChatDayRun().run { print("| \($0.hour) | \($0.received) | \(($0.usedMb * 100).rounded() / 100) | \(($0.rssMb * 100).rounded() / 100) |") }
    let growth = (result.growthMbPerHour * 10_000).rounded() / 10_000
    print("送った \(result.sent)・届いた \(result.received)・投げ銭と加入 \(result.support)・一覧の最大 \(result.largestDisplay)・移り変わりの区切り \(result.insights.chat.count)")
    print("13時間目からの傾き: 毎時 \(growth) MB")
    return (0...50).contains(result.sent - result.received) && growth < 0.02 && result.largestDisplay <= 4_000
}

let arguments = CommandLine.arguments.dropFirst()
do {
    if arguments.first == "--serve", let name = arguments.last {
        try serve(name)
        exit(0)
    }
    if arguments.first == "--day" {
        exit(day() ? 0 : 1)
    }
    let names = arguments.filter { !$0.hasPrefix("--") }
    if names.isEmpty { throw ContractError("testdata/load/ のファイル名を渡す（例 viewers-10k.json）") }
    var passed = true
    for name in names {
        let result = try await measure(name, usesURLSession: !arguments.contains("--socket"))
        print(result.markdown)
        passed = passed && result.failures.isEmpty
    }
    exit(passed ? 0 : 1)
} catch {
    try? FileHandle.standardError.write(contentsOf: Data("\(error)\n".utf8))
    exit(2)
}
