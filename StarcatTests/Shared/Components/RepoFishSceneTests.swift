//
//  RepoFishSceneTests.swift
//  StarcatTests
//
//  详情空态按模拟时间验证刷新和避让，不依赖真实窗口、鼠标或墙上时钟。
//

import SwiftUI
import Testing
@testable import Starcat

/// 使用同一时刻的画面比较输入效果，避免把正常摆尾误判为鼠标反馈。
@Suite("详情未选中时的字符鱼群", .serialized)
@MainActor
struct RepoFishSceneTests {
    @Test("每 80 毫秒显示一个字形，全文出现半秒后光标第一次熄灭")
    func typingCadence() {
        #expect(RepoDetailTypewriter.frame(at: 0, glyphCount: 13) == .typing(0))
        #expect(RepoDetailTypewriter.frame(at: 0.08, glyphCount: 13) == .typing(1))
        #expect(RepoDetailTypewriter.frame(at: 1.03, glyphCount: 13) == .typing(12))
        #expect(RepoDetailTypewriter.frame(at: 1.04, glyphCount: 13) == .finished(cursor: true))
        #expect(RepoDetailTypewriter.frame(at: 1.54, glyphCount: 13) == .finished(cursor: false))
        #expect(RepoDetailTypewriter.frame(at: 2.04, glyphCount: 13) == .finished(cursor: true))
    }

    @Test("打字、换行和光标闪烁均不改变全文占位")
    func typingLayout() throws {
        func render(_ frame: RepoDetailTypewriter) throws -> CGImage {
            let content = Text(verbatim: "选择一个 Gist\nSelect a Gist")
                .font(InterfaceScale.large.font(.bodyEmphasis))
                .multilineTextAlignment(.center)
                .textRenderer(frame)
                .padding(6)
            return try #require(ImageRenderer(content: content).cgImage)
        }

        let start = try render(.typing(0))
        let partial = try render(.typing(3))
        let visible = try render(.finished(cursor: true))
        let hidden = try render(.finished(cursor: false))
        for image in [start, partial, visible] {
            #expect(image.width == hidden.width)
            #expect(image.height == hidden.height)
        }
        let startPixels = try #require(start.dataProvider?.data) as Data
        let partialPixels = try #require(partial.dataProvider?.data) as Data
        let visiblePixels = try #require(visible.dataProvider?.data) as Data
        let hiddenPixels = try #require(hidden.dataProvider?.data) as Data
        #expect(startPixels != partialPixels)
        #expect(visiblePixels != hiddenPixels)
    }

    @Test("入场限帧，空闲十秒降频，三十秒停止请求下一帧")
    func idleCadence() {
        #expect(RepoFishScene.frameInterval(idle: 0) == 1.0 / 60)
        #expect(RepoFishScene.frameInterval(idle: 9.99) == 1.0 / 60)
        #expect(RepoFishScene.frameInterval(idle: 10) == 1.0 / 30)
        #expect(RepoFishScene.frameInterval(idle: 29.99) == 1.0 / 30)
        #expect(RepoFishScene.frameInterval(idle: 30) == nil)
    }

    @Test("空态任务取消后退出，不再推进鱼群")
    func cancelledPlayback() async {
        // 收到首帧再取消，确保覆盖已经启动的循环，不靠固定延时猜测时机。
        let (frames, continuation) = AsyncStream<Void>.makeStream()
        let start = CACurrentMediaTime()
        var count = 0
        let playback = Task { @MainActor in
            defer { continuation.finish() }
            await RepoFishScene.play(lastInteraction: { start }) { _ in
                count += 1
                continuation.yield()
            }
        }
        var iterator = frames.makeAsyncIterator()
        _ = await iterator.next()
        let beforeCancellation = count
        playback.cancel()
        await playback.value
        #expect(beforeCancellation > 0)
        #expect(count == beforeCancellation)
    }

    @Test("超过空闲上限时直接退出，不再绘制")
    func idlePlayback() async {
        let lastInteraction = CACurrentMediaTime() - 31
        await RepoFishScene.play(lastInteraction: { lastInteraction }) { _ in
            Issue.record("空闲后仍在请求新帧")
        }
    }

    @Test("卡顿恢复后不追赶整个暂停时间")
    func boundedStep() {
        var scene = RepoFishScene()
        scene.advance(by: 60, size: CGSize(width: 629, height: 422), pointer: nil)
        #expect(scene.elapsed == 0.15)
    }

    @Test("同主题重复进入共用摆尾帧，切换主题重新着色")
    func sharedFrames() async throws {
        let dark = await RepoFishArtwork.load(dark: true)
        let second = await RepoFishArtwork.load(dark: true)
        let light = await RepoFishArtwork.load(dark: false)
        for species in RepoFishArtwork.Species.allCases {
            let frames = try #require(dark.frames[species])
            #expect(frames.count == 32)
            #expect(frames.first === second.frames[species]?.first)
            #expect(frames.first !== light.frames[species]?.first)
        }
    }

    @Test("仅靠近鱼的指针引起避让，离群较远时保持原轨迹")
    func pointerAvoidance() async throws {
        let artwork = await RepoFishArtwork.load(dark: true)
        let size = CGSize(width: 629, height: 422)
        func pixels(pointer: CGPoint?) throws -> Data {
            var scene = RepoFishScene()
            scene.advance(by: 0.1, size: size, pointer: pointer)
            let renderer = ImageRenderer(content: Canvas { [scene] context, bounds in
                scene.draw(in: context, size: bounds, artwork: artwork)
            }.frame(width: size.width, height: size.height))
            return try #require(renderer.cgImage?.dataProvider?.data) as Data
        }

        let initial = try pixels(pointer: nil)
        let nearby = try pixels(pointer: CGPoint(x: 175, y: 108))
        let distant = try pixels(pointer: CGPoint(x: size.width / 2, y: size.height / 2))
        #expect(initial != nearby)
        #expect(initial == distant)
    }
}
