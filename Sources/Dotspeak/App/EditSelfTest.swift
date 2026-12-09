import Foundation

/// A check of speaking to edit against the language model macOS has on this Mac. Nothing is fetched and
/// nothing leaves the Mac. Where Apple Intelligence is off or missing, it says so and checks nothing.
///
///     DOTSPEAK_HOME=<scratch> Dotspeak --self-test edit
@MainActor
enum EditSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static func note(_ what: String) { print("     \(what)") }

    private static func edit(_ text: String, as said: String) async -> (text: String?, took: Double) {
        let began = Date()
        let result: String? = await withCheckedContinuation { done in
            Editor.edit(text, as: said) { done.resume(returning: $0) }
        }
        return (result, Date().timeIntervalSince(began))
    }

    static func run() async -> Int {
        Editor.real = true
        defer { Editor.real = false }
        guard Editor.standing == .ready else {
            note("macOS's model is not there on this Mac (\(Editor.standing)): \(SettingsPane.editWords(Editor.standing).words)")
            return SelfTest.finish()
        }
        Editor.warm()
        let long = "I just wanted to quickly let you know that the photos from Saturday have finally arrived, and you can pick whichever ones you like the most."
        let shorter = await edit(long, as: "Make this shorter")
        note(String(format: "shorter, in %.2f s: %@", shorter.took, shorter.text ?? "nothing"))
        check((shorter.text?.count ?? 0) > 10 && (shorter.text?.count ?? 999) < long.count && shorter.text?.lowercased().contains("photos") == true, "edit: \"make this shorter\" gives a shorter text that says the same")
        check(shorter.text?.hasPrefix("\"") == false && shorter.text?.lowercased().hasPrefix("here") == false, "edit: the text alone comes back, with nothing said around it")

        let list = await edit("We need milk, eggs, bread and coffee.", as: "Turn this into a list")
        note(String(format: "a list, in %.2f s: %@", list.took, (list.text ?? "nothing").replacingOccurrences(of: "\n", with: " / ")))
        let lines = (list.text ?? "").split(separator: "\n")
        check(lines.count >= 4 && ["milk", "eggs", "bread", "coffee"].allSatisfy { list.text?.lowercased().contains($0) == true }, "edit: \"turn this into a list\" gives a line for each thing")

        let spelt = await edit(" teh quick brwon fox jumps over the lazy dog\n", as: "Fix the spelling")
        note(String(format: "spelling, in %.2f s: %@", spelt.took, (spelt.text ?? "nothing").replacingOccurrences(of: "\n", with: "\\n")))
        check(spelt.text?.lowercased().contains("the quick brown fox jumps over the lazy dog") == true, "edit: \"fix the spelling\" does")
        check(spelt.text?.hasPrefix(" ") == true && spelt.text?.hasSuffix("\n") == true, "edit: the space before the text and the line break after it are kept")
        check(max(shorter.took, list.took, spelt.took) < 10, "edit: each within ten seconds")
        return SelfTest.finish()
    }
}
