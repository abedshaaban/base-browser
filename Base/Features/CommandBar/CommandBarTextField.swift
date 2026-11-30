import AppKit
import SwiftUI

/// AppKit text field for the command bar: grabs focus on appear, routes ↑/↓/⏎/⎋ to the model,
/// and renders inline completions as a selected suffix.
struct CommandBarTextField: NSViewRepresentable {
    let model: CommandBarModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingTextField(string: model.query)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = model.mode == .newTab ? "Search or enter URL…" : "Enter URL or search…"
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)

        model.onCompletion = { [weak field] full, typed in
            guard let editor = field?.currentEditor() as? NSTextView, editor.string == typed else { return }
            let typedLength = (typed as NSString).length
            editor.string = full
            editor.setSelectedRange(NSRange(location: typedLength, length: (full as NSString).length - typedLength))
        }
        model.onShowText = { [weak field] text, unselected in
            guard let editor = field?.currentEditor() as? NSTextView else { return }
            // Set directly, so the results stay those of what was typed until the user types again.
            editor.string = text
            editor.setSelectedRange(NSRange(location: unselected, length: (text as NSString).length - unselected))
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: CommandBarModel

        init(model: CommandBarModel) { self.model = model }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  let editor = field.currentEditor() else { return }
            let text = editor.string
            let caretAtEnd = editor.selectedRange.location == (text as NSString).length
            model.update(text: text, allowCompletion: caretAtEnd && text.count > model.query.count)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                model.moveSelection(-1)
            case #selector(NSResponder.moveDown(_:)):
                model.moveSelection(1)
            case #selector(NSResponder.insertNewline(_:)):
                model.activateSelection()
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                model.cancel()
            case #selector(NSResponder.insertTab(_:)):
                // Accept the inline completion.
                if model.completion != nil {
                    textView.moveToEndOfDocument(nil)
                    model.update(text: textView.string, allowCompletion: false)
                }
            default:
                return false
            }
            return true
        }
    }
}

private final class FocusingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        Task { [weak self] in
            guard let self, let window else { return }
            window.makeFirstResponder(self)
            currentEditor()?.selectAll(nil)
        }
    }
}
