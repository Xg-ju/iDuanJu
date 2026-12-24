import XCTest
@testable import STV

/// 本机内核回环传输：VPN 系统代理不能劫持 127.0.0.1 请求；
/// 连接失败要恢复内核重试，错误要说人话而不是英文 URLError。
final class CoreLoopbackNetTests: XCTestCase {

    func testLoopbackSessionDisablesSystemProxy() {
        let config = CoreLoopbackNet.session.configuration
        let proxy = config.connectionProxyDictionary ?? [:]
        XCTAssertEqual(proxy["HTTPEnable"] as? Int, 0)
        XCTAssertEqual(proxy["HTTPSEnable"] as? Int, 0)
        XCTAssertEqual(proxy["SOCKSEnable"] as? Int, 0)
    }

    func testOnlyConnectionNeverEstablishedRetriesAfterRecovery() {
        // 连接没建立：请求确定没到内核，POST 重试也不会重复执行。
        XCTAssertTrue(CoreLoopbackNet.shouldRecoverAndRetry(.cannotConnectToHost))
        XCTAssertTrue(CoreLoopbackNet.shouldRecoverAndRetry(.cannotFindHost))
        // 超时/中途断开：可能已执行，不自动重试（只恢复内核供下次手动重试）。
        XCTAssertFalse(CoreLoopbackNet.shouldRecoverAndRetry(.timedOut))
        XCTAssertFalse(CoreLoopbackNet.shouldRecoverAndRetry(.networkConnectionLost))
        XCTAssertFalse(CoreLoopbackNet.shouldRecoverAndRetry(.cancelled))
    }

    func testConnectionErrorIsHumanReadable() {
        let message = CoreConnectionError(code: .cannotConnectToHost,
                                          recoveryAttempted: true).errorDescription ?? ""
        XCTAssertTrue(message.contains("本机抖音内核"))
        XCTAssertTrue(message.contains("VPN"))
        XCTAssertFalse(message.contains("Could not connect"))
    }
}
