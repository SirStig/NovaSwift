import Foundation
import NovaSwiftKit
import NovaSwiftStory

/// Game commands are registered by `GameContainerView.registerConsoleCommands()`.
@MainActor
final class ConsoleController: ObservableObject {
    @Published var isPresented = false

    /// Defer a turn: publishing straight from a key handler trips "Publishing changes from within view updates".
    func setPresented(_ presented: Bool) {
        guard presented != isPresented else { return }
        Task { isPresented = presented }
    }

    /// Only used by the narrow (phone) layout.
    @Published var tab: DevConsoleTab = .console
    @Published var checksMode: DevChecksMode = .diagnostics
    let log = ConsoleLogStore()

    struct Command {
        let name: String
        let summary: String
        let usage: String
        let run: (_ args: [String]) throws -> String
    }

    struct CommandError: Error {
        let message: String
    }

    private(set) var commands: [String: Command] = [:]
    @Published private(set) var submittedHistory: [String] = []

    /// Cached here because the browser view is rebuilt on every tab switch.
    @Published private(set) var ncbIndex = NCBIndex.empty
    private var ncbStamp: UUID?

    func buildNCBIndexIfNeeded(game: NovaGame?, stamp: UUID) async {
        guard ncbStamp != stamp else { return }
        guard let game else {
            ncbIndex = .empty
            ncbStamp = stamp
            return
        }
        let built = await Task.detached(priority: .userInitiated) { NCBIndex.build(from: game) }.value
        ncbIndex = built
        ncbStamp = stamp
    }

    init() {
        registerBuiltins()
    }

    func register(_ command: Command) {
        commands[command.name] = command
    }

    func submit(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submittedHistory.append(trimmed)
        log.appendCommandEcho("> \(trimmed)")

        let tokens = Self.tokenize(trimmed)
        guard let name = tokens.first else { return }
        let args = Array(tokens.dropFirst())

        guard let command = commands[name.lowercased()] else {
            log.appendError("Unknown command: \(name). Type 'help' for a list.")
            return
        }
        do {
            let result = try command.run(args)
            if !result.isEmpty { log.appendOutput(result) }
        } catch let error as CommandError {
            log.appendError(error.message)
        } catch {
            log.appendError("\(error)")
        }
    }

    /// `"quoted strings"` stay one token.
    static func tokenize(_ input: String) -> [String] {
        DebugConsole.tokenize(input)   // shared with the Godot dev console (NovaSwiftStory/DebugConsole.swift)
    }

    private func registerBuiltins() {
        register(Command(
            name: "help", summary: "List commands, or show usage for one.",
            usage: "help [command]"
        ) { [weak self] args in
            guard let self else { return "" }
            if let name = args.first {
                guard let c = self.commands[name.lowercased()] else {
                    throw CommandError(message: "Unknown command: \(name)")
                }
                return "\(c.usage)\n  \(c.summary)"
            }
            return self.commands.values
                .sorted { $0.name < $1.name }
                .map { "\($0.name.padding(toLength: 14, withPad: " ", startingAt: 0)) \($0.summary)" }
                .joined(separator: "\n")
        })

        register(Command(
            name: "clear", summary: "Clear the console scrollback.", usage: "clear"
        ) { [weak self] _ in
            self?.log.clear()
            return ""
        })

        register(Command(
            name: "echo", summary: "Print the given text back.", usage: "echo <text>"
        ) { args in
            args.joined(separator: " ")
        })

        register(Command(
            name: "history", summary: "List commands run this session.", usage: "history"
        ) { [weak self] _ in
            guard let self, !self.submittedHistory.isEmpty else { return "No commands run yet." }
            return self.submittedHistory.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
        })
    }
}
