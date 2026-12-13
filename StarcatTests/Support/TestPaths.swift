//
//  TestPaths.swift
//  StarcatTests
//
//  定位测试包之外的仓库文件和静态样例。
//

import Foundation

/// 将源码路径固定在 StarcatTests/Support，避免各套件依赖自身目录深度或测试进程的工作目录。
enum TestPaths {
    private static let testsDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let repositoryRoot = testsDirectory.deletingLastPathComponent()
    static let fixtures = testsDirectory.appendingPathComponent("Fixtures", isDirectory: true)
}
