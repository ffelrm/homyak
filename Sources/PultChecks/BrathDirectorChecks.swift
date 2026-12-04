import Foundation
import AppKit
import BrathCore
import BrathArt
import BrathProtocol
import BrathApp

@MainActor
func brathDirectorChecks() throws {
    let pixels = Dictionary(uniqueKeysWithValues: BrathFrames.poses.map { (String(describing: $0), brathSprite($0).pixels) })
    for random in [0.0, 0.5, 1.0] {
        let d = BrathDirector(now: 0, peek: BrathPeek(random: { random }))
        var majorStarts: [(Double, BrathRoutine)] = []
        var lastMajor: Double = -1
        var lastMinor: Double = 0
        var lastVisibleChange = 0.0
        var priorScene = d.scene
        for step in 0...6000 {
            let time = Double(step) / 10
            _ = d.tick(now: time, idleSeconds: 0, locked: false)
            let scene = d.scene
            if pixels[String(describing: scene.pose)] != pixels[String(describing: priorScene.pose)] || scene.centerX != priorScene.centerX || scene.lift != priorScene.lift || scene.mirrored != priorScene.mirrored || scene.hidden != priorScene.hidden {
                lastVisibleChange = time
            }
            check(time - lastVisibleChange <= 8.101, "Фактические пиксели или положение меняются не реже раза в 8 секунд")
            priorScene = scene
            if d.majorStarted != lastMajor, let kind = d.lastMajor {
                majorStarts.append((d.majorStarted, kind))
                lastMajor = d.majorStarted
            }
            check(d.minorStarted - lastMinor <= 8.101, "Мелкое действие не реже раза в 8 секунд")
            if d.minorStarted != lastMinor {
                check([.lookLeft, .lookRight, .ear, .sniff, .quickGroom].contains(d.scene.routine), "Старт мелкого действия подтверждён сценой")
            }
            lastMinor = d.minorStarted
            check(time - lastMinor <= 8.101, "В бодрствовании нет долгой неподвижности")
        }
        check((20...60.1).contains(majorStarts.first?.0 ?? -1), "Первое крупное действие через 20–60 секунд")
        for (a, b) in zip(majorStarts, majorStarts.dropFirst()) {
            check(a.1 != b.1, "Мешок не повторяет крупное действие подряд")
            check((20...60.1).contains(b.0 - a.0), "Крупные действия через 20–60 секунд")
        }
    }
    let sleeper = BrathDirector(now: 0, peek: BrathPeek(random: { 0.5 }))
    _ = sleeper.tick(now: 119.9, idleSeconds: 119.9, locked: false)
    check(sleeper.scene.routine != .sleep && sleeper.scene.routine != .fallAsleep, "До 120 секунд бодрствует")
    _ = sleeper.tick(now: 120, idleSeconds: 120, locked: false)
    expectEqual(sleeper.scene.routine, .fallAsleep)
    _ = sleeper.tick(now: 121, idleSeconds: 121, locked: false)
    let first = try require(sleeper.scene.letters.first)
    _ = sleeper.tick(now: 121.5, idleSeconds: 121.5, locked: false)
    let second = try require(sleeper.scene.letters.first)
    check(second.y < first.y && second.x > first.x, "Буквы поднимаются вправо")
    check(sleeper.scene.mirrored && sleeper.scene.extent == 56, "Спит головой вправо")
    _ = sleeper.tick(now: 122, idleSeconds: 0, locked: false)
    expectEqual(sleeper.scene.routine, .wake)
    let d = BrathDirector(now: 0, peek: BrathPeek(random: { 0.5 }))
    _ = d.tick(now: 0, idleSeconds: 0, locked: false)
    _ = d.hover(true, at: 1)
    _ = d.tick(now: 1.4, idleSeconds: 0, locked: false)
    check(d.scene.centerX + 16 <= 0 && d.scene.extent == -24, "Наведение загоняет в норку за 0,4 секунды")
    _ = d.hover(false, at: 2)
    _ = d.tick(now: 2.39, idleSeconds: 0, locked: false)
    expectEqual(d.scene.extent, -24)
    _ = d.tick(now: 2.4, idleSeconds: 0, locked: false)
    expectEqual(d.scene.routine, .emerge)
    _ = d.hover(true, at: 2.8)
    _ = d.tick(now: 3.2, idleSeconds: 0, locked: false)
    expectEqual(d.scene.extent, -24)
    check(!d.handle(.copied, at: 3.3).contains(.glow(.eat)), "В норке свечение выключено")
    let emerging = BrathDirector(now: 0, peek: BrathPeek(random: { 0.5 }))
    _ = emerging.hover(true, at: 1)
    _ = emerging.hover(false, at: 2)
    _ = emerging.tick(now: 2.4, idleSeconds: 0, locked: false)
    _ = emerging.tick(now: 3.6, idleSeconds: 0, locked: false)
    check(emerging.scene.centerX > -2, "После 0,5 секунды носа и 0,6 головы начинается выход")
    _ = emerging.handle(.copied, at: 3.6)
    let emergeReaction = emerging.tick(now: 3.9, idleSeconds: 0, locked: false)
    check(emerging.scene.routine == .eat && emergeReaction.contains(.glow(.eat)), "Во время выглядывания событие возвращает на место и запускает реакцию")
    for routine in BrathRoutine.allCases {
        for step in 0..<80 {
            let scene = routine.scene(elapsed: Double(step) / 10, reduceMotion: true)
            expectEqual(scene.centerX, BrathScene.restX)
            expectEqual(scene.lift, 0)
            check(scene.letters.count <= 1, "Без движения не больше одной неподвижной z")
        }
    }
    let reduced = BrathDirector(now: 0, peek: BrathPeek(random: { 0 }))
    reduced.reduceMotion = true
    for step in 0...1300 {
        _ = reduced.tick(now: Double(step) / 10, idleSeconds: 0, locked: false)
        check(reduced.scene.routine != .burrow && reduced.scene.centerX == BrathScene.restX, "Без движения нет норки и прогулки")
    }
    _ = reduced.hover(true, at: 131)
    check(reduced.scene.hidden && reduced.scene.extent == -24, "Без движения наведение сразу скрывает")
    let reaction = BrathDirector(now: 0, peek: BrathPeek(random: { 0 }), peekImmediately: true)
    _ = reaction.tick(now: 0, idleSeconds: 0, locked: false)
    _ = reaction.tick(now: 0.4, idleSeconds: 0, locked: false)
    _ = reaction.tick(now: 1, idleSeconds: 0, locked: false)
    check(!reaction.handle(.snapped, at: 1).contains(.glow(.snap)), "Реакция ждёт возвращения из норки")
    let cues = reaction.tick(now: 1.3, idleSeconds: 0, locked: false)
    expectEqual(reaction.scene.centerX, BrathScene.restX)
    check(cues.contains(.glow(.snap)), "После возвращения жмурится со свечением")
    check(reaction.handle(.copied, at: 1.4).isEmpty, "Снимок подавляет копирование")
    let tour = BrathDirector(now: 0, peek: BrathPeek(random: { 0.5 }))
    _ = tour.handle(.tour, at: 0)
    let expectedTour: [BrathRoutine] = [.idle, .lookLeft, .lookRight, .ear, .sniff, .burrow, .walk, .jumps, .tumble, .groom, .eat, .squint, .layoutHop, .fallAsleep, .sleep, .wake]
    var seen: [BrathRoutine] = [.idle]
    var glows = 0
    var finished: Double?
    for step in 1...600 {
        let time = Double(step) / 10
        let cues = tour.tick(now: time, idleSeconds: 0, locked: false)
        if !tour.isTouring { finished = time; break }
        if seen.last != tour.scene.routine { seen.append(tour.scene.routine) }
        glows += cues.filter { if case .glow = $0 { return true }; return false }.count
    }
    expectEqual(seen, expectedTour)
    check(finished != nil && finished! <= 60 && glows == 2, "Показ заканчивается за минуту, два свечения")
    expectEqual(tour.scene.routine, .idle)
    let interrupted = BrathDirector(now: 0, peek: BrathPeek(random: { 0 }))
    _ = interrupted.tick(now: 19.6, idleSeconds: 0, locked: false)
    _ = interrupted.handle(.tour, at: 19.7)
    var tourEnded: Double?
    for step in 197...900 {
        let time = Double(step) / 10
        _ = interrupted.tick(now: time, idleSeconds: 0, locked: false)
        if !interrupted.isTouring && tourEnded == nil { tourEnded = time }
        if let end = tourEnded, time < end + 20 {
            expectEqual(interrupted.majorStarted, -1)
        }
    }
    _ = tour.handle(.tour, at: 71)
    _ = tour.hover(true, at: 72)
    check(!tour.isTouring, "Наведение прерывает показ")
    _ = tour.tick(now: 73, idleSeconds: 0, locked: true)
    expectEqual(tour.handle(.copied, at: 74), [])
    check(tour.tick(now: 75, idleSeconds: 0, locked: false).contains(.show), "После разблокировки снова виден")
    for event: BrathEvent in [.copied, .snapped, .layoutFixed] {
        let waking = BrathDirector(now: 0, peek: BrathPeek(random: { 0.5 }))
        _ = waking.tick(now: 120, idleSeconds: 120, locked: false)
        _ = waking.tick(now: 121, idleSeconds: 121, locked: false)
        expectEqual(waking.scene.routine, .sleep)
        let cues = waking.handle(event, at: 122)
        switch event {
        case .copied:
            expectEqual(waking.scene.routine, .eat)
            check(cues.contains(.glow(.eat)), "Копирование будит со свечением")
        case .snapped:
            expectEqual(waking.scene.routine, .squint)
            check(cues.contains(.glow(.snap)), "Снимок будит со свечением")
        case .layoutFixed:
            expectEqual(waking.scene.routine, .layoutHop)
            check(!cues.contains(.glow(.eat)) && !cues.contains(.glow(.snap)), "Раскладка будит без свечения")
        default: break
        }
        _ = waking.tick(now: 124, idleSeconds: 124, locked: false)
        check(waking.scene.routine != .sleep && waking.scene.routine != .fallAsleep && waking.scene.letters.isEmpty, "После реакции возвращается к бодрствованию")
    }
    try brathHomeChecks()
    let notch = CGRect(x: 771.5, y: 1085, width: 185, height: 32)
    for side: BrathSide? in [nil, .left, .right] {
        expectEqual(NotchWindow.windowFrame(notch: notch, side: side), CGRect(x: 892.5, y: 1085, width: 156, height: 32))
    }
    check(!NotchWindow.containsWing(location: CGPoint(x: 900, y: 1100), notch: notch), "Вырез не зона наведения")
    check(NotchWindow.containsWing(location: CGPoint(x: 1020, y: 1100), notch: notch, extent: 84), "Наведение учитывает прогулку")
    let hoverDirector = BrathDirector(now: 0, peek: BrathPeek(random: { 0 }))
    let window = NotchWindow(notch: notch)
    defer { window.close() }
    var hoverTime = 0.0
    func apply(_ cues: [BrathCue]) { for cue in cues { window.apply(cue, now: hoverTime) } }
    window.onHover = { inside in apply(hoverDirector.hover(inside, at: hoverTime)) }
    apply(hoverDirector.tick(now: hoverTime, idleSeconds: 0, locked: false))
    func poll(_ x: CGFloat, _ time: Double) {
        hoverTime = time
        window.pollHover(location: CGPoint(x: x, y: 1100), now: time)
        apply(hoverDirector.tick(now: time, idleSeconds: 0, locked: false))
    }
    poll(900, 0.1)
    check(window.ignoresMouseEvents && hoverDirector.scene.routine == .idle, "Над вырезом мышь проходит и не прячет")
    poll(975, 1)
    check(window.ignoresMouseEvents && hoverDirector.scene.routine == .hide, "pollHover сразу освобождает мышь и прячет")
    poll(975, 1.4)
    expectEqual(hoverDirector.scene.extent, -24)
    poll(975, 2)
    check(hoverDirector.hoverReturnDeadline == nil && window.ignoresMouseEvents, "Удержание мыши сохраняет норку")
    poll(1100, 3)
    poll(975, 3.4)
    check(hoverDirector.hoverReturnDeadline == nil && hoverDirector.scene.routine == .hide, "Возврат в срок выхода отменяет выглядывание")
    poll(1100, 4)
    poll(1100, 4.4)
    expectEqual(hoverDirector.scene.routine, .emerge)
    poll(1100, 6)
    check(hoverDirector.scene.routine != .hide && window.ignoresMouseEvents, "После ухода выходит, мышь вне шторки проходит")
    let cancellations = BrathDirector(now: 0, peek: BrathPeek(random: { 0 }), peekImmediately: true)
    var starts = 0
    var cancelled = 0
    var priorStart = -1.0
    var priorKind: BrathRoutine?
    for step in 0...6000 {
        let time = Double(step) / 10
        _ = cancellations.tick(now: time, idleSeconds: 0, locked: false)
        if cancellations.majorStarted != priorStart {
            check(cancellations.lastMajor != priorKind, "Прерывания не приводят к повтору крупного действия")
            priorStart = cancellations.majorStarted
            priorKind = cancellations.lastMajor
            starts += 1
        }
        if starts >= 5 && cancelled < 30 && cancellations.scene.routine == .ear {
            if cancelled % 2 == 0 {
                _ = cancellations.hover(true, at: time)
                _ = cancellations.hover(false, at: time)
            } else { _ = cancellations.handle(.snapped, at: time) }
            cancelled += 1
        }
    }
    expectEqual(cancelled, 30)
    check(starts >= 10, "После многократной отмены подготовки мешок продолжает работать")
    check(BrathPanel.overlayLevel.rawValue > NSWindow.Level.mainMenu.rawValue)
}
