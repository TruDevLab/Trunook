import Testing
@testable import Trunook

@Suite("Навигация настроек и знакомства")
struct NavigationTests {
    @Test("Каждая вкладка входит ровно в одну группу")
    func settingsGroups() {
        let groups = NavigationGroup.allCases.map(\.tabs)
        #expect(groups.allSatisfy { !$0.isEmpty })
        let tabs = groups.flatMap { $0 }
        #expect(tabs.count == SettingsSelection.Tab.allCases.count)
        #expect(Set(tabs) == Set(SettingsSelection.Tab.allCases))
        #expect(SettingsSelection.Tab.agents.group == .ai)
        #expect(SettingsSelection.Tab.caffeine.group == .tools)
        #expect(SettingsSelection.Tab.named("inNotch") == .music)
        #expect(SettingsSelection.Tab.named("tools") == .windows)
    }

    @Test("Поиск находит агента, VPN и преобразование файлов")
    func search() {
        let topics = HelpBook.topics
        #expect(SettingsSelection.Tab.agents.matches("Codex", topics: topics))
        #expect(SettingsSelection.Tab.systemEvents.matches("VPN", topics: topics))
        #expect(!SettingsSelection.Tab.music.matches("Codex", topics: topics))
        #expect(SettingsSelection.Tab.shelf.matches("ZIP", topics: topics))
        #expect(SettingsSelection.Tab.model.matches("Ollama", topics: topics))
        #expect(SettingsSelection.Tab.allCases.allSatisfy { $0.matches("  ", topics: topics) })
    }

    @Test("Справка ведёт к отдельным вкладкам функций")
    func helpRoutes() {
        #expect(HelpBook.topic(id: "externalAgents")?.tab == .agents)
        #expect(HelpBook.topic(id: "caffeine")?.tab == .caffeine)
        #expect(HelpBook.topic(id: "windows")?.tab == .windows)
        #expect(HelpBook.topic(id: "systemEvents")?.tab == .systemEvents)
        #expect(HelpBook.topic(id: "record")?.tab == .record)
    }

    @Test("Группы возможностей охватывают все функции знакомства")
    func features() {
        let features = NavigationGroup.allCases.flatMap(WelcomeModel.Feature.features(in:))
        #expect(features.count == WelcomeModel.Feature.allCases.count)
        #expect(Set(features) == Set(WelcomeModel.Feature.allCases))
        #expect(WelcomeModel.Feature.externalAgents.group == .ai)
        #expect(WelcomeModel.Feature.systemEvents.group == .notifications)
    }

    @Test("Меню шагов сохраняет порядок и видимость настройки")
    func steps() {
        for uses in [Set<WelcomeFlow.Use>(), Set(WelcomeFlow.Use.allCases)] {
            let visible = WelcomeFlow.steps(uses: uses)
            let grouped = WelcomeModel.StepGroup.allCases.flatMap { $0.steps(in: visible) }
            #expect(grouped == visible)
            #expect(grouped.allSatisfy { $0.group.steps(in: visible).contains($0) })
        }
    }
}
