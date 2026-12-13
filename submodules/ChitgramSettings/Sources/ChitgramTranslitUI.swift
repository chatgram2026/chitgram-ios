import Foundation
import UIKit
import Display
import TelegramCore
import AccountContext
import PresentationDataUtils
import ChitgramCore

/// Whether a chat offers Lotin ↔ Kirill for this text (Android `UzTranslit.offerFor`): Cyrillic always; Latin while
/// Chitgram speaks Uzbek or when the text has an Uzbek o' / g' in it, so English messages do not get the item.
public func chitgramOffersTranslit(_ text: String) -> Bool {
    return ChitgramUzTranslit.offer(for: text, languageCode: ChitgramStrings.language == .uz ? "uz" : "")
}

/// The message menu's "Lotin ↔ Kirill" (891): the message's text in the other alphabet under "Kirillcha" (892) or
/// "Lotincha" (893), with Copy and Close (Android `UzTranslit.show`).
public func chitgramTranslitAlert(context: AccountContext, text: String, copied: @escaping () -> Void) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let toLatin = ChitgramUzTranslit.isCyrillic(text)
    let result = toLatin ? ChitgramUzTranslit.toLatin(text) : ChitgramUzTranslit.toCyrillic(text)
    return textAlertController(context: context, title: ChitgramStrings.get(toLatin ? 893 : 892), text: result, actions: [
        TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Close, action: {}),
        TextAlertAction(type: .defaultAction, title: presentationData.strings.Conversation_ContextMenuCopy, action: {
            UIPasteboard.general.string = result
            copied()
        })
    ])
}

/// The send button menu's row for what is typed: "Kirillga o'girish" (894) or "Lotinga o'girish" (895); nil when the
/// text is not one to offer it for.
public func chitgramTranslitInputTitle(_ text: String) -> String? {
    if !chitgramOffersTranslit(text) {
        return nil
    }
    return ChitgramStrings.get(ChitgramUzTranslit.isCyrillic(text) ? 895 : 894)
}

/// What is typed, turned word by word into the other alphabet (Android `UzTranslit.convertInPlace`): each word keeps its
/// formatting, and what lies between words (custom emoji, links, mentions, quotes and lists) stays as it is. The caret
/// goes to the end.
public func chitgramTranslitInputState(_ state: ChatTextInputState) -> ChatTextInputState {
    let text = state.inputText
    let replacements = ChitgramUzTranslit.wordReplacements(text.string)
    if replacements.isEmpty {
        return state
    }
    var result = state
    // last word first (as `wordReplacements` gives them), so the ranges of the earlier ones stay valid
    for (range, replacement) in replacements {
        if range.location + range.length > text.length {
            continue
        }
        let attributes = text.attributes(at: range.location, effectiveRange: nil)
        result = result.replacingFlatRange(range, with: NSAttributedString(string: replacement, attributes: attributes))
    }
    let end = result.content.length
    return ChatTextInputState(content: result.content, selectionRange: end ..< end)
}
