import AppKit
import EventKit

/// NSMenuItem that runs a closure when clicked. Saves wiring up target/action
/// selectors for every dynamic item.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        self.target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

/// Owns the status-bar item and (re)builds its menu from scheduler state.
@MainActor
final class MenuBarController {
    private let statusItem: NSStatusItem
    private let scheduler: MeetingScheduler
    private let calendar: CalendarService
    private let onJoin: (Meeting) -> Void
    private let onTestAlert: () -> Void
    private let icon = NSImage(systemSymbolName: "person.2.wave.2.fill",
                               accessibilityDescription: "InMyFace")

    /// A meeting starting within this window counts as "near" for the
    /// minutes-when-imminent menubar style.
    private let imminentWindow: TimeInterval = 15 * 60

    /// Offer these as quick "remind me in N min" choices.
    private let nudgeChoices = [1, 5, 10, 15, 30]

    init(scheduler: MeetingScheduler,
         calendar: CalendarService,
         onJoin: @escaping (Meeting) -> Void,
         onTestAlert: @escaping () -> Void) {
        self.scheduler = scheduler
        self.calendar = calendar
        self.onJoin = onJoin
        self.onTestAlert = onTestAlert
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        rebuild()
    }

    func rebuild() {
        updateStatusTitle()

        let menu = NSMenu()
        let meetings = Array(scheduler.meetings.prefix(10))

        // Calendar access gate.
        if calendar.access != .granted {
            let warn = NSMenuItem(title: "⚠︎ Calendar access needed", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
            menu.addItem(ClosureMenuItem(title: "Open Privacy Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(url)
                }
            })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Quit InMyFace", keyEquivalent: "q") {
                NSApp.terminate(nil)
            })
            statusItem.menu = menu
            return
        }

        // Header: distinguish meetings happening now from the next one up.
        let now = Date()
        let ongoing = meetings.filter { $0.start <= now && now < $0.end }
        let upcoming = meetings.filter { $0.start > now }

        if ongoing.isEmpty && upcoming.isEmpty {
            let none = NSMenuItem(title: "No upcoming meetings", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            for m in ongoing.prefix(2) {
                let item = NSMenuItem(title: happeningHeader(m), action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
            if let next = upcoming.first {
                let item = NSMenuItem(title: nextHeader(next), action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        // Active custom nudges.
        if !scheduler.customNudges.isEmpty {
            menu.addItem(.separator())
            let label = NSMenuItem(title: "Pending reminders", action: nil, keyEquivalent: "")
            label.isEnabled = false
            menu.addItem(label)
            for nudge in scheduler.customNudges {
                let mins = max(0, Int(nudge.fireDate.timeIntervalSinceNow / 60))
                let item = ClosureMenuItem(title: "  ⏰ \(nudge.meeting.title) — in \(mins) min (cancel)") { [weak self] in
                    self?.scheduler.cancelNudge(nudge.id)
                }
                menu.addItem(item)
            }
        }

        // Upcoming meetings, each with a submenu of actions.
        if !meetings.isEmpty {
            menu.addItem(.separator())
            let label = NSMenuItem(title: "Upcoming", action: nil, keyEquivalent: "")
            label.isEnabled = false
            menu.addItem(label)
            for meeting in meetings {
                menu.addItem(meetingItem(meeting))
            }
        }

        // Calendars + Settings.
        menu.addItem(.separator())
        menu.addItem(calendarsMenuItem())
        menu.addItem(settingsMenuItem())

        #if DEVELOPER
        menu.addItem(developerMenuItem())
        #endif

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Quit InMyFace", keyEquivalent: "q") {
            NSApp.terminate(nil)
        })

        statusItem.menu = menu
    }

    #if DEVELOPER
    /// Debug-only overlay previews so we can eyeball the takeover (including
    /// the split layout) without waiting for a real meeting.
    private func developerMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Developer", action: nil, keyEquivalent: "")
        let sub = NSMenu()

        sub.addItem(ClosureMenuItem(title: "Preview single (sample)") { [weak self] in
            self?.scheduler.presentNow([Meeting.sample(offset: 45, joinable: true)])
        })
        sub.addItem(ClosureMenuItem(title: "Preview split — 2 samples") { [weak self] in
            self?.scheduler.presentNow([
                Meeting.sample(title: "Design Review", offset: 45, joinable: true, color: "#4C8BF5"),
                Meeting.sample(title: "1:1 Sync", offset: 45, joinable: true, color: "#34A853")
            ])
        })
        sub.addItem(ClosureMenuItem(title: "Preview split — 3 samples") { [weak self] in
            self?.scheduler.presentNow([
                Meeting.sample(title: "Standup", offset: 45, joinable: true, color: "#4C8BF5"),
                Meeting.sample(title: "Design Review", offset: 45, joinable: true, color: "#34A853"),
                Meeting.sample(title: "Roadmap", offset: 45, joinable: true, color: "#EA4335")
            ])
        })

        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "Preview next real event") { [weak self] in
            if let next = self?.scheduler.meetings.first {
                self?.scheduler.presentNow([next])
            }
        })
        sub.addItem(ClosureMenuItem(title: "Preview next 2 real as split") { [weak self] in
            let next = Array(self?.scheduler.meetings.prefix(2) ?? [])
            self?.scheduler.presentNow(next)
        })

        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "Refresh calendars now") { [weak self] in
            self?.scheduler.refresh()
        })

        item.submenu = sub
        return item
    }
    #endif

    // MARK: - Building blocks

    private func meetingItem(_ meeting: Meeting) -> NSMenuItem {
        let item = NSMenuItem(title: meetingLabel(meeting), action: nil, keyEquivalent: "")
        if meeting.isJoinable {
            item.image = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)
        }

        let sub = NSMenu()
        if meeting.isJoinable {
            sub.addItem(ClosureMenuItem(title: "Join now") { [weak self] in
                self?.onJoin(meeting)
            })
            sub.addItem(.separator())
        }
        let remindLabel = NSMenuItem(title: "Remind me in…", action: nil, keyEquivalent: "")
        remindLabel.isEnabled = false
        sub.addItem(remindLabel)
        for m in nudgeChoices {
            sub.addItem(ClosureMenuItem(title: "  \(m) min") { [weak self] in
                self?.scheduler.addCustomNudge(for: meeting, minutes: m)
            })
        }
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "Never alert for meetings like this…") { [weak self] in
            self?.editKeywords(.skip,
                               calendarKey: meeting.calendarKey,
                               calendarTitle: meeting.calendarTitle,
                               adding: Preferences.keyword(fromTitle: meeting.title))
        })
        item.submenu = sub
        return item
    }

    private func calendarsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Calendars", action: nil, keyEquivalent: "")
        let sub = NSMenu()

        let cals = calendar.allCalendars()

        if cals.isEmpty {
            let empty = NSMenuItem(title: "No calendars found", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        }

        var lastSource: String?
        for cal in cals {
            let source = cal.source?.title ?? "Other"
            if source != lastSource {
                if lastSource != nil { sub.addItem(.separator()) }
                let hdr = NSMenuItem(title: source, action: nil, keyEquivalent: "")
                hdr.isEnabled = false
                sub.addItem(hdr)
                lastSource = source
            }
            sub.addItem(calendarItem(cal))
        }

        item.submenu = sub
        return item
    }

    private func key(for cal: EKCalendar) -> String {
        Preferences.calendarKey(source: cal.source?.title, title: cal.title)
    }

    /// The two per-calendar title filters.
    private enum KeywordList {
        case alert   // only titles containing one of these alert
        case skip    // titles containing any of these never alert

        func words(for key: String) -> [String] {
            switch self {
            case .alert: return Preferences.includeKeywords(for: key)
            case .skip: return Preferences.excludeKeywords(for: key)
            }
        }

        func set(_ words: [String], for key: String) {
            switch self {
            case .alert: Preferences.setIncludeKeywords(words, for: key)
            case .skip: Preferences.setExcludeKeywords(words, for: key)
            }
        }
    }

    /// One calendar: a submenu with an enable toggle and keyword filters.
    private func calendarItem(_ cal: EKCalendar) -> NSMenuItem {
        let id = key(for: cal)
        let enabled = Preferences.isCalendarEnabled(id)
        let alertWords = KeywordList.alert.words(for: id)
        let skipWords = KeywordList.skip.words(for: id)

        var title = cal.title
        if !alertWords.isEmpty || !skipWords.isEmpty { title += " — filtered" }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.state = enabled ? .on : .off

        let sub = NSMenu()
        let toggle = ClosureMenuItem(title: enabled ? "Enabled" : "Disabled") { [weak self] in
            Preferences.setCalendar(id, enabled: !enabled)
            self?.scheduler.refresh()
            self?.rebuild()
        }
        toggle.state = enabled ? .on : .off
        sub.addItem(toggle)

        sub.addItem(.separator())
        addKeywordSection(.alert, to: sub, cal: cal,
                          status: alertWords.isEmpty
                              ? "Alerts on: all events"
                              : "Alerts on titles with: \(alertWords.joined(separator: ", "))",
                          editTitle: "Set alert keywords…",
                          clearTitle: alertWords.isEmpty ? nil : "Clear alert keywords (alert on all)")

        sub.addItem(.separator())
        addKeywordSection(.skip, to: sub, cal: cal,
                          status: skipWords.isEmpty
                              ? "Skips: nothing"
                              : "Skips titles with: \(skipWords.joined(separator: ", "))",
                          editTitle: "Set skip keywords…",
                          clearTitle: skipWords.isEmpty ? nil : "Clear skip keywords")

        item.submenu = sub
        return item
    }

    private func addKeywordSection(_ list: KeywordList, to sub: NSMenu, cal: EKCalendar,
                                   status: String, editTitle: String, clearTitle: String?) {
        let id = key(for: cal)
        let statusItem = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        sub.addItem(statusItem)

        sub.addItem(ClosureMenuItem(title: editTitle) { [weak self] in
            self?.editKeywords(list, calendarKey: id, calendarTitle: cal.title)
        })
        if let clearTitle {
            sub.addItem(ClosureMenuItem(title: clearTitle) { [weak self] in
                list.set([], for: id)
                self?.scheduler.refresh()
                self?.rebuild()
            })
        }
    }

    /// Prompt for a calendar's comma-separated alert or skip keywords,
    /// optionally pre-filled with one more to add.
    private func editKeywords(_ list: KeywordList, calendarKey: String, calendarTitle: String,
                              adding extra: String? = nil) {
        var current = list.words(for: calendarKey)
        if let extra { current = Preferences.adding(extra, to: current) }

        let alert = NSAlert()
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        switch list {
        case .alert:
            alert.messageText = "Alert keywords for “\(calendarTitle)”"
            alert.informativeText = "Only events whose title contains one of these words will alert. Separate with commas. Leave blank to alert on all events in this calendar."
            field.placeholderString = "e.g. standup, 1:1, review"
        case .skip:
            alert.messageText = "Skip keywords for “\(calendarTitle)”"
            alert.informativeText = "Events whose title contains any of these words never alert, even if they match an alert keyword. Separate with commas. Leave blank to skip nothing."
            field.placeholderString = "e.g. focus time, lunch, OOO"
        }
        field.stringValue = current.joined(separator: ", ")
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeFirstResponder(field)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let words = field.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        list.set(words, for: calendarKey)
        scheduler.refresh()
        rebuild()
    }

    private func settingsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()

        // Launch at login.
        let launch = ClosureMenuItem(title: "Launch at login") { [weak self] in
            let now = Preferences.launchAtLogin
            let applied = LoginItem.setEnabled(!now)
            Preferences.launchAtLogin = applied
            self?.rebuild()
        }
        launch.state = Preferences.launchAtLogin ? .on : .off
        sub.addItem(launch)

        sub.addItem(.separator())

        // Lead time.
        let leadLabel = NSMenuItem(title: "Show takeover before start", action: nil, keyEquivalent: "")
        leadLabel.isEnabled = false
        sub.addItem(leadLabel)
        for secs in [0, 30, 60, 120, 300] {
            let title = secs == 0 ? "  At start time" : "  \(secs / 60 == 0 ? "\(secs) sec" : "\(secs / 60) min")"
            let choice = ClosureMenuItem(title: title) { [weak self] in
                Preferences.leadTimeSeconds = secs
                self?.rebuild()
            }
            choice.state = (Preferences.leadTimeSeconds == secs) ? .on : .off
            sub.addItem(choice)
        }

        sub.addItem(.separator())

        // Snooze length.
        let snoozeLabel = NSMenuItem(title: "Snooze length", action: nil, keyEquivalent: "")
        snoozeLabel.isEnabled = false
        sub.addItem(snoozeLabel)
        for m in [1, 5, 10, 15] {
            let choice = ClosureMenuItem(title: "  \(m) min") { [weak self] in
                Preferences.snoozeMinutes = m
                self?.rebuild()
            }
            choice.state = (Preferences.snoozeMinutes == m) ? .on : .off
            sub.addItem(choice)
        }

        sub.addItem(.separator())

        // Only joinable toggle.
        let onlyJoinable = ClosureMenuItem(title: "Only meetings with a join link") { [weak self] in
            Preferences.onlyJoinable.toggle()
            self?.rebuild()
        }
        onlyJoinable.state = Preferences.onlyJoinable ? .on : .off
        sub.addItem(onlyJoinable)

        sub.addItem(.separator())

        // Sound.
        let soundToggle = ClosureMenuItem(title: "Play a sound on takeover") { [weak self] in
            Preferences.soundEnabled.toggle()
            self?.rebuild()
        }
        soundToggle.state = Preferences.soundEnabled ? .on : .off
        sub.addItem(soundToggle)

        let soundItem = NSMenuItem(title: "Sound", action: nil, keyEquivalent: "")
        let soundSub = NSMenu()
        for name in Preferences.availableSounds {
            // Selecting a sound also previews it.
            let choice = ClosureMenuItem(title: "  \(name)") { [weak self] in
                Preferences.soundName = name
                NSSound(named: name)?.play()
                self?.rebuild()
            }
            choice.state = (Preferences.soundName == name) ? .on : .off
            soundSub.addItem(choice)
        }
        soundItem.submenu = soundSub
        sub.addItem(soundItem)

        sub.addItem(.separator())

        // Menu bar appearance.
        let menubarLabel = NSMenuItem(title: "Menu bar shows", action: nil, keyEquivalent: "")
        menubarLabel.isEnabled = false
        sub.addItem(menubarLabel)
        for style in Preferences.MenubarStyle.allCases {
            let choice = ClosureMenuItem(title: "  \(style.label)") { [weak self] in
                Preferences.menubarStyle = style
                self?.rebuild()
            }
            choice.state = (Preferences.menubarStyle == style) ? .on : .off
            sub.addItem(choice)
        }

        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "Test Alert") { [weak self] in
            self?.onTestAlert()
        })

        item.submenu = sub
        return item
    }

    // MARK: - Formatting

    private func updateStatusTitle() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading

        switch Preferences.menubarStyle {
        case .iconOnly:
            button.image = icon
            button.title = ""
        case .dayOfMonth:
            // Just the date number, no icon — compact, In-Your-Face style.
            button.image = nil
            button.title = "\(Calendar.current.component(.day, from: Date()))"
        case .imminentMinutes:
            button.image = icon
            if let next = scheduler.meetings.first,
               next.start.timeIntervalSinceNow > 0,
               next.start.timeIntervalSinceNow <= imminentWindow {
                button.title = " " + TimeFormat.menubar(to: next.start)
            } else {
                button.title = ""
            }
        }
    }

    private func meetingLabel(_ meeting: Meeting) -> String {
        "\(TimeFormat.clock(meeting.start))  ·  \(meeting.title)"
    }

    private func nextHeader(_ meeting: Meeting) -> String {
        "Next: \(meeting.title) — \(TimeFormat.relative(to: meeting.start))"
    }

    private func happeningHeader(_ meeting: Meeting) -> String {
        "● Happening now: \(meeting.title) — ends \(TimeFormat.relative(to: meeting.end))"
    }
}
