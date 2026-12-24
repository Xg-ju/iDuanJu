import UIKit
import XCTest
@testable import STV

/// 切账号在途回调守卫：旧账号请求回包必须被丢弃，账号变更本身成功后
/// 递增代次；账号 sheet 高度钳制不留大片空白也不过高。
@MainActor
final class CoreAccountGuardTests: XCTestCase {

    private func uniqueMode() -> String { "test-\(UUID().uuidString)" }

    func testInFlightRequestDiscardedAfterSwitch() async throws {
        let mode = uniqueMode()
        let inFlight = await CoreAccountGuard.classify(
            path: "/api/v1/modes/\(mode)/feed", query: [], body: nil, method: "GET")
        let switching = await CoreAccountGuard.classify(
            path: "/api/v1/auth/\(mode)/accounts/abc/switch",
            query: [], body: nil, method: "POST")
        // 切换成功递增代次，自己的回包不被丢弃。
        try await switching.verifySuccess()
        // 切换前发出的请求：成功回包与错误回包都换成 stale 丢弃。
        do {
            try await inFlight.verifySuccess()
            XCTFail("旧账号结果应被丢弃")
        } catch {
            XCTAssertTrue(error.isStaleAccount)
        }
        do {
            try await inFlight.verifyFailure(CoreAPIError(
                code: "need_login", message: "旧账号失效", action: nil, status: 401))
            XCTFail("旧账号错误应被丢弃")
        } catch {
            XCTAssertTrue(error.isStaleAccount)
        }
        // 切换后新发的请求不受影响。
        let fresh = await CoreAccountGuard.classify(
            path: "/api/v1/modes/\(mode)/feed", query: [], body: nil, method: "GET")
        try await fresh.verifySuccess()
    }

    func testBodySourceAndAllModesClassification() async throws {
        let mode = uniqueMode()
        let body = try JSONSerialization.data(withJSONObject: ["source": mode, "id": "1"])
        let interact = await CoreAccountGuard.classify(
            path: "/api/v1/play/interact", query: [], body: body, method: "POST")
        let status = await CoreAccountGuard.classify(
            path: "/api/v1/auth/status", query: [], body: nil, method: "GET")
        let logout = await CoreAccountGuard.classify(
            path: "/api/v1/auth/\(mode)/logout", query: [], body: nil, method: "POST")
        try await logout.verifySuccess()
        for stale in [interact, status] {
            do {
                try await stale.verifySuccess()
                XCTFail("应被丢弃")
            } catch {
                XCTAssertTrue(error.isStaleAccount)
            }
        }
        // 释放播放会话与账号无关，不守卫。
        let close = await CoreAccountGuard.classify(
            path: "/api/v1/play/session-1", query: [], body: nil, method: "DELETE")
        try await close.verifySuccess()
    }

    func testCompanionSyncBumpsAllKnownModes() async throws {
        let mode = uniqueMode()
        let inFlight = await CoreAccountGuard.classify(
            path: "/api/v1/modes/\(mode)/feed", query: [], body: nil, method: "GET")
        let sync = await CoreAccountGuard.classify(
            path: "/api/v1/companion/sync", query: [], body: Data("{}".utf8), method: "POST")
        try await sync.verifySuccess()
        do {
            try await inFlight.verifySuccess()
            XCTFail("伴侣同步登录后旧回调应被丢弃")
        } catch {
            XCTAssertTrue(error.isStaleAccount)
        }
    }

    func testContentSizedSheetHeightClamp() {
        XCTAssertEqual(ContentSizedSheet.height(content: 10, chrome: 97),
                       ContentSizedSheet.minHeight)
        let huge = ContentSizedSheet.height(content: 100_000, chrome: 97)
        XCTAssertLessThanOrEqual(huge, UIScreen.main.bounds.height * 0.92)
        XCTAssertEqual(ContentSizedSheet.height(content: 300, chrome: 72), 372)
    }
}
