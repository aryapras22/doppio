import XCTest
@testable import IslandCore

final class LocalModelTests: XCTestCase {
    func testFindsLlamaServersWithNameAndPort() {
        let blob = "/Users/arya/.ollama/models/blobs/sha256-3e4c"
        let ps = """
          810 /opt/homebrew/opt/ollama/bin/ollama serve
          901 llama-server -m ajax-base-Q4_K_M.gguf --alias Ajax --jinja -ngl 99 --host 127.0.0.1 --port 8083
          902 /opt/homebrew/bin/llama-server --port 9000 -m /models/Qwen4-35B-Q2.gguf
          903 llama-server --model /My Models/tiny.gguf -ngl 99
          904 /opt/homebrew/Cellar/ollama/0.40.26/libexec/lib/ollama/llama-server --model \(blob) --port 55767 --no-webui
          905 vim llama-server -m notes.gguf
          906 /bin/sh /Users/arya/bin/llama-server-wrapper --port 1
          907 tail -f llama-server.log
        """
        XCTAssertEqual(LocalModelScan.processes(psOutput: ps), [
            LocalModelProcess(pid: 901, name: "Ajax", port: 8083),
            LocalModelProcess(pid: 902, name: "Qwen4-35B-Q2", port: 9000),
            LocalModelProcess(pid: 903, name: "tiny", port: 8080),
            LocalModelProcess(pid: 904, name: "sha256-3e4c", port: 55767, ollamaBlob: blob),
        ])
    }

    func testReadsBusyStateFromSlots() {
        func busy(_ json: String) -> Bool? { LocalModelScan.isBusy(slots: Data(json.utf8)) }
        XCTAssertEqual(busy(#"[{"id":0,"is_processing":false},{"id":1,"is_processing":true}]"#), true)
        XCTAssertEqual(busy(#"[{"id":0,"is_processing":false}]"#), false)
        XCTAssertNil(busy(#"{"error":{"code":503,"message":"Loading model","type":"unavailable_error"}}"#))
    }

    func testReadsOllamaNamesAndBlob() {
        XCTAssertEqual(LocalModelScan.ollamaLoadedNames(ps: Data(#"{"models":[{"name":"qwen3:4b","size":1}]}"#.utf8)), ["qwen3:4b"])
        let show = ##"{"modelfile":"# FROM qwen3:4b\n\nFROM /Users/arya/.ollama/models/blobs/sha256-3e4c\nTEMPLATE x"}"##
        XCTAssertEqual(LocalModelScan.ollamaBlob(show: Data(show.utf8)), "/Users/arya/.ollama/models/blobs/sha256-3e4c")
    }

    func testBusyPercentIsShareOfElapsedTimeAndNeverNegative() {
        XCTAssertEqual(LocalModelScan.busyPercent(from: 1_000_000_000, to: 3_500_000_000, seconds: 5), 50)
        XCTAssertEqual(LocalModelScan.busyPercent(from: 3_000_000_000, to: 1_000_000_000, seconds: 5), 0)
    }
}
