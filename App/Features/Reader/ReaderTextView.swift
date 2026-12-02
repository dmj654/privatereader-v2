import SwiftUI
import UIKit

/// 长按选字后只保留四个动作。菜单由系统以“选中文字上方浮层”的形式弹出，
/// 不再使用底部自绘工具栏；这里只负责把动作回传给 SwiftUI。
enum ReaderSelectionAction {
    case copy
    case explain
    case purify
    case webSearch

    var title: String {
        switch self {
        case .copy: return "复制"
        case .explain: return "解释"
        case .purify: return "净化"
        case .webSearch: return "搜索网页"
        }
    }

    var symbol: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .explain: return "text.magnifyingglass"
        case .purify: return "eraser.line.dashed"
        case .webSearch: return "safari"
        }
    }
}

/// 统一定义四个菜单动作，分页和滚动两个 UITextView 共用，避免两边行为漂移。
enum ReaderSelectionMenu {
    static func build(textView: UITextView,
                      text: String,
                      handler: @escaping (ReaderSelectionAction, String) -> Void) -> UIMenu {
        let actions = [ReaderSelectionAction.copy, .explain, .purify, .webSearch]
        let items = actions.map { action in
            UIAction(title: action.title,
                     image: UIImage(systemName: action.symbol)) { _ in
                // 先清掉系统选区再回传，避免菜单收起后选区手柄还留在正文上。
                textView.selectedRange = NSRange(location: 0, length: 0)
                handler(action, text)
            }
        }
        return UIMenu(children: items)
    }
}

/// 只读正文渲染。用 UITextView 保证与 CoreText 分页的行宽一致。
///
/// 这里同时承担三件事：
/// 1. 显示当前页；
/// 2. 长按选中文字，弹出只含四个动作的系统浮层菜单；
/// 3. 单击九宫格翻页（文字视图自己接点击，不能再盖一层 tapGrid，
///    否则长按永远到不了 UITextView）。
struct ReaderTextView: UIViewRepresentable {
    let attributedText: NSAttributedString
    let background: UIColor
    let textInsets: UIEdgeInsets
    var isInteractive: Bool = false
    var dismissToken: Int = 0
    var onTapAt: ((CGPoint, CGSize) -> Void)?
    var onSelectionChanged: ((String) -> Void)?
    var onSelectionAction: ((ReaderSelectionAction, String) -> Void)?
    /// 朗读高亮不再烘进 attributedText：每句只改这一段背景色，
    /// 避免整页 UITextView 重新排版，也避免长按选区被清掉。
    var highlightRange: NSRange? = nil
    var highlightColor: UIColor? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ReaderSelectableTextView {
        let view = ReaderSelectableTextView()
        view.isEditable = false
        view.isSelectable = isInteractive
        view.isScrollEnabled = false
        view.textContainerInset = textInsets
        view.textContainer.lineFragmentPadding = 0
        view.backgroundColor = background
        view.delegate = context.coordinator
        view.isUserInteractionEnabled = isInteractive
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)

        if isInteractive {
            let tap = UITapGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handleTap(_:)))
            tap.cancelsTouchesInView = false
            view.addGestureRecognizer(tap)
        }
        view.attributedText = attributedText
        context.coordinator.applyHighlight(to: view,
                                           range: highlightRange,
                                           color: highlightColor,
                                           force: true)
        return view
    }

    func updateUIView(_ view: ReaderSelectableTextView, context: Context) {
        context.coordinator.parent = self
        // 这句判断是听书流畅度的关键：朗读状态每句都会让 SwiftUI 重算 body，
        // 但页面正文并没有变。无条件重设 attributedText 会整页重排、清掉选区。
        let textChanged = !view.attributedText.isEqual(to: attributedText)
        if textChanged {
            let selection = view.selectedRange
            view.attributedText = attributedText
            let length = view.textStorage.length
            if selection.location != NSNotFound,
               selection.location + selection.length <= length {
                view.selectedRange = selection
            } else {
                view.selectedRange = NSRange(location: 0, length: 0)
            }
        }
        view.backgroundColor = background
        view.textContainerInset = textInsets
        view.isSelectable = isInteractive
        view.isUserInteractionEnabled = isInteractive
        if dismissToken != context.coordinator.lastDismissToken {
            context.coordinator.lastDismissToken = dismissToken
            view.selectedRange = NSRange(location: 0, length: 0)
        }
        context.coordinator.applyHighlight(to: view,
                                           range: highlightRange,
                                           color: highlightColor,
                                           force: textChanged)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ReaderTextView
        var lastDismissToken = 0
        private var lastHighlightRange: NSRange?
        private var lastHighlightColor: UIColor?
        private var suppressNextTap = false

        init(_ parent: ReaderTextView) {
            self.parent = parent
            self.lastDismissToken = parent.dismissToken
        }

        /// 只改高亮那一段的背景色，不碰正文和选区。
        func applyHighlight(to view: UITextView,
                            range: NSRange?,
                            color: UIColor?,
                            force: Bool) {
            guard force
                    || range != lastHighlightRange
                    || color != lastHighlightColor else { return }

            let length = view.textStorage.length
            view.textStorage.beginEditing()
            if let old = lastHighlightRange,
               old.location != NSNotFound,
               old.length > 0,
               old.location + old.length <= length {
                view.textStorage.removeAttribute(.backgroundColor, range: old)
            }
            if let range,
               range.location != NSNotFound,
               range.length > 0,
               range.location + range.length <= length,
               let color {
                view.textStorage.addAttribute(.backgroundColor, value: color, range: range)
                lastHighlightRange = range
            } else {
                lastHighlightRange = nil
            }
            lastHighlightColor = color
            view.textStorage.endEditing()
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? UITextView else { return }
            if suppressNextTap {
                suppressNextTap = false
                return
            }
            // 正在选字时，点一下正文只收起选择，不翻页。
            guard view.selectedRange.length == 0 else {
                view.selectedRange = NSRange(location: 0, length: 0)
                parent.onSelectionChanged?("")
                suppressNextTap = true
                return
            }
            parent.onTapAt?(gesture.location(in: view), view.bounds.size)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            if range.length > 0 {
                let text = (textView.text as NSString).substring(with: range)
                parent.onSelectionChanged?(text)
            } else {
                parent.onSelectionChanged?("")
            }
        }

        func textView(_ textView: UITextView,
                      editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            // 用系统浮层菜单，位置在选中文字上方；只放四个动作。
            guard range.length > 0,
                  let handler = parent.onSelectionAction else { return nil }
            let text = (textView.text as NSString).substring(with: range)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ReaderSelectionMenu.build(textView: textView, text: text, handler: handler)
        }
    }
}

/// 系统长按菜单会带“查询 / 翻译 / 分享”等一长串动作。
/// 这里关掉原生动作，只保留系统选择手柄和自定义的四项浮层菜单。
final class ReaderSelectableTextView: UITextView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        false
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        // 不注册任何原生编辑菜单。
    }
}
