import Foundation
import Testing
@testable import InMyFace

@Suite("Config")
struct ConfigTests {

    @Test
    func testRoundTrip() throws {
        var cfg = Config()
        cfg.leadTimeSeconds = 120
        cfg.snoozeMinutes = 10
        cfg.onlyJoinable = true
        cfg.menubarStyle = "dayOfMonth"
        cfg.soundEnabled = false
        cfg.soundName = "Hero"
        cfg.launchAtLogin = true
        cfg.disabledCalendars = ["iCloud›Family", "Google›Holidays"]
        cfg.calendarKeywords = ["iCloud›Family": ["Dad", "Ambrose"]]
        cfg.calendarExcludeKeywords = ["Google›Work": ["Focus time", "Lunch"]]

        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(Config.self, from: data)
        #expect(cfg == decoded)
    }

    // Older / partial files must decode, filling every missing field with its
    // default rather than throwing.
    @Test
    func testPartialDecodeUsesDefaults() throws {
        let json = #"{ "soundName": "Ping", "disabledCalendars": ["iCloud›Fam"] }"#
        let cfg = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(cfg.soundName == "Ping")
        #expect(cfg.disabledCalendars == ["iCloud›Fam"])
        // Untouched fields fall back to defaults.
        #expect(cfg.leadTimeSeconds == 60)
        #expect(cfg.snoozeMinutes == 5)
        #expect(cfg.menubarStyle == "iconOnly")
        #expect(cfg.soundEnabled)
        #expect(!cfg.launchAtLogin)
        #expect(cfg.calendarKeywords.isEmpty)
        #expect(cfg.calendarExcludeKeywords.isEmpty)
    }

    @Test
    func testEmptyJSONDecodesToDefaults() throws {
        let cfg = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        #expect(cfg == Config())
    }

    @Test
    func testCalendarKeyFormat() {
        #expect(Preferences.calendarKey(source: "iCloud", title: "Family") == "iCloud›Family")
        // Missing source falls back to a stable placeholder.
        #expect(Preferences.calendarKey(source: nil, title: "Work") == "Other›Work")
    }

    @Test
    func testIncludeKeywords() {
        // No keywords → everything passes.
        #expect(Preferences.titlePasses("Anything", include: [], exclude: []))
        // Case-insensitive substring.
        #expect(Preferences.titlePasses("Lunch with Dad", include: ["Dad", "Ambrose"], exclude: []))
        #expect(Preferences.titlePasses("ambrose piano recital", include: ["Dad", "Ambrose"], exclude: []))
        // No match → filtered out.
        #expect(!Preferences.titlePasses("Grocery run", include: ["Dad", "Ambrose"], exclude: []))
    }

    @Test
    func testExcludeKeywords() {
        // Case-insensitive substring hit → skipped.
        #expect(!Preferences.titlePasses("Weekly FOCUS TIME", include: [], exclude: ["focus time"]))
        // No hit → still alerts.
        #expect(Preferences.titlePasses("Design review", include: [], exclude: ["focus time", "lunch"]))
    }

    @Test
    func testExcludeWinsOverInclude() {
        let include = ["Dad"]
        let exclude = ["carpool"]
        #expect(Preferences.titlePasses("Dinner with Dad", include: include, exclude: exclude))
        #expect(!Preferences.titlePasses("Dad carpool", include: include, exclude: exclude))
        // Still has to match an include keyword when there are some.
        #expect(!Preferences.titlePasses("Book club", include: include, exclude: exclude))
    }

    @Test
    func testAddingKeyword() {
        #expect(Preferences.adding("Standup", to: []) == ["Standup"])
        #expect(Preferences.adding("  Standup ", to: ["Lunch"]) == ["Lunch", "Standup"])
        // Case-insensitive duplicates and blanks leave the list alone.
        #expect(Preferences.adding("standup", to: ["Standup"]) == ["Standup"])
        #expect(Preferences.adding("   ", to: ["Lunch"]) == ["Lunch"])
    }

    @Test
    func testKeywordFromTitle() {
        #expect(Preferences.keyword(fromTitle: "Weekly Sync") == "Weekly Sync")
        // Commas would split into separate keywords, so stop at the first.
        #expect(Preferences.keyword(fromTitle: "Lunch, team offsite") == "Lunch")
        #expect(Preferences.keyword(fromTitle: "  Standup  ") == "Standup")
    }
}
