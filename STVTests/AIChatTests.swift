import XCTest
@testable import STV

final class AIChatTests: XCTestCase {

    func testRememberCommand() {
        XCTAssertEqual(AIChatStore.rememberCommand("记住我喜欢悬疑剧"), "我喜欢悬疑剧")
        XCTAssertEqual(AIChatStore.rememberCommand("请记住：我叫小明"), "我叫小明")
        XCTAssertEqual(AIChatStore.rememberCommand("记一下, 每周五追剧"), "每周五追剧")
        XCTAssertNil(AIChatStore.rememberCommand("记住"))
        XCTAssertNil(AIChatStore.rememberCommand("今天看什么"))
    }

    func testParseArgs() {
        XCTAssertEqual(AIChatStore.parseArgs(#"{"keyword":"甜宠"}"#)["keyword"] as? String, "甜宠")
        XCTAssertTrue(AIChatStore.parseArgs("not json").isEmpty)
        XCTAssertTrue(AIChatStore.parseArgs("{}").isEmpty)
    }

    func testSpeakableStripsMarkdown() {
        let s = AIChatSpeaker.speakable("# 标题\n**重点**看[这里](https://x.com)\n\n第二段")
        XCTAssertFalse(s.contains("#"))
        XCTAssertFalse(s.contains("*"))
        XCTAssertFalse(s.contains("https://"))
        XCTAssertTrue(s.contains("重点"))
        XCTAssertTrue(s.contains("这里"))
        let code = AIChatSpeaker.speakable("前```swift\nlet a=1\n```后")
        XCTAssertFalse(code.contains("let a"))
    }

    func testChunks() {
        let chunks = AIChatSpeaker.chunks("第一句话比较长比较长比较长。第二句话也比较长比较长比较长！短")
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks.joined(), "第一句话比较长比较长比较长。第二句话也比较长比较长比较长！短")
        XCTAssertTrue(AIChatSpeaker.chunks("").isEmpty)
    }

    func testSessionCodableRoundTrip() throws {
        var session = AIChatSession(title: "找剧")
        session.messages = [
            AIChatMessage(role: .user, text: "推荐甜宠", imageFile: "a.jpg"),
            AIChatMessage(role: .assistant, text: "这几部不错",
                          searchCards: [AIChatSearchCard(id: "1", title: "剧A",
                                                         group: "短剧", meta: "共80集")],
                          searchKeyword: "甜宠"),
        ]
        let data = try JSONEncoder().encode([session])
        let back = try JSONDecoder().decode([AIChatSession].self, from: data)
        XCTAssertEqual(back, [session])
    }

    func testToolDefinitionsWellFormed() {
        let names = AIChatStore.toolDefinitions.compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        }
        XCTAssertEqual(Set(names), ["search_drama", "remember_fact", "watch_history", "current_time"])
        for tool in AIChatStore.toolDefinitions {
            XCTAssertEqual(tool["type"] as? String, "function")
            let fn = tool["function"] as? [String: Any]
            XCTAssertNotNil(fn?["parameters"])
        }
    }

    @MainActor
    func testSystemPromptContainsNameAndMemory() {
        let store = AIChatStore.shared
        let oldName = store.name
        let oldMemories = store.memories
        defer {
            store.name = oldName
            store.clearMemories()
            for m in oldMemories { store.addMemory(m) }
        }
        store.name = "小樱"
        store.addMemory("喜欢悬疑剧")
        let prompt = store.systemPrompt()
        XCTAssertTrue(prompt.contains("小樱"))
        XCTAssertTrue(prompt.contains("喜欢悬疑剧"))
    }
}
