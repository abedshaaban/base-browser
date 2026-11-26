import Foundation

/// A DevTools-style look for WebKit's Web Inspector: flat text tabs with a blue underline,
/// neutral greys instead of the system accent colour, and Chrome's syntax colours.
///
/// The inspector is WebKit's own web app, so this is a stylesheet layered on top of it. It only
/// overrides colours and the tab strip; if a WebKit update renames something, the affected rule
/// stops applying and the stock look shows through — nothing breaks. Turn it off in the Develop menu.
enum InspectorSkin {
    static let styleID = "base-inspector-skin"

    /// JavaScript that installs (or removes) the stylesheet in the inspector's page.
    /// Evaluates to `true` once applied, `false` if the page isn't ready yet.
    static func script(enabled: Bool) -> String {
        let encoded = (try? JSONEncoder().encode(css)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
        (() => {
          if (!document.head || !document.body) return false;
          let style = document.getElementById('\(styleID)');
          if (!\(enabled)) { if (style) style.remove(); return true; }
          if (!style) {
            style = document.createElement('style');
            style.id = '\(styleID)';
            document.head.appendChild(style);
          }
          style.textContent = \(encoded);
          return true;
        })()
        """
    }

    /// Runs `action` (JavaScript using the inspector's `WI` object) once the inspector has finished starting.
    /// Evaluates to `true` when it ran.
    static func whenReady(_ action: String) -> String {
        """
        (() => {
          if (typeof WI === 'undefined' || typeof InspectorFrontendHost === 'undefined' || !WI.tabBrowser) return false;
          try { \(action) } catch (error) { console.error(error); }
          return true;
        })()
        """
    }

    static let dockRight = "InspectorFrontendHost.requestSetDockSide('right');"
    static let showElements = "WI.showElementsTab();"

    private static let palette = """
    :root, body, body.mac-platform, body.window-inactive, body.window-docked-inactive {
      --base-accent: #1a73e8;
      --base-toolbar: #f1f3f4;
      --base-surface: #ffffff;
      --base-hover: rgba(60, 64, 67, 0.08);
      --base-divider: #d3d6da;
      --base-text: #202124;
      --base-text-dim: #5f6368;
      --base-tag: #881280;
      --base-attribute: #994500;
      --base-value: #1a1aa6;
      --base-keyword: #aa0d91;
      --base-string: #c41a16;
      --base-number: #1c00cf;
      --base-comment: #236e25;
      --base-property: #c80000;
      --base-selection: #cfe8fc;
      --base-selection-text: #202124;
      --base-selection-dim: #e8eaed;
    }
    @media (prefers-color-scheme: dark) {
      :root, body, body.mac-platform, body.window-inactive, body.window-docked-inactive {
        --base-accent: #8ab4f8;
        --base-toolbar: #292a2d;
        --base-surface: #202124;
        --base-hover: rgba(232, 234, 237, 0.08);
        --base-divider: #3c4043;
        --base-text: #e8eaed;
        --base-text-dim: #9aa0a6;
        --base-tag: #5db0d7;
        --base-attribute: #9bbbdc;
        --base-value: #f29766;
        --base-keyword: #c58af9;
        --base-string: #f28b54;
        --base-number: #9980ff;
        --base-comment: #898989;
        --base-property: #5cd5fb;
        --base-selection: #10629d;
        --base-selection-text: #ffffff;
        --base-selection-dim: #3c4043;
      }
    }
    """

    private static let variables = """
    :root, body, body.mac-platform, body.window-inactive, body.window-docked-inactive {
      --background-color: var(--base-surface) !important;
      --background-color-content: var(--base-surface) !important;
      --background-color-alternate: var(--base-surface) !important;
      --background-color-secondary: var(--base-toolbar) !important;
      --background-color-intermediate: var(--base-toolbar) !important;
      --background-color-tertiary: var(--base-toolbar) !important;
      --panel-background-color: var(--base-toolbar) !important;
      --panel-background-color-light: var(--base-toolbar) !important;
      --text-color: var(--base-text) !important;
      --text-color-secondary: var(--base-text-dim) !important;
      --text-color-active: var(--base-accent) !important;
      --border-color: var(--base-divider) !important;
      --border-color-secondary: var(--base-divider) !important;
      --glyph-color: var(--base-text-dim) !important;
      --glyph-color-active: var(--base-accent) !important;
      --glyph-color-active-pressed: var(--base-accent) !important;
      --selected-background-color: var(--base-selection) !important;
      --selected-background-color-active: var(--base-selection) !important;
      --selected-background-color-unfocused: var(--base-selection-dim) !important;
      --selected-background-color-hover: var(--base-hover) !important;
      --selected-foreground-color: var(--base-selection-text) !important;
      --selected-secondary-text-color: var(--base-selection-text) !important;
      --link-text-color: var(--base-accent) !important;
      --even-zebra-stripe-row-background-color: var(--base-surface) !important;
      --odd-zebra-stripe-row-background-color: var(--base-surface) !important;
      --syntax-highlight-string-color: var(--base-string) !important;
      --syntax-highlight-regexp-color: var(--base-string) !important;
      --syntax-highlight-number-color: var(--base-number) !important;
      --syntax-highlight-bigint-color: var(--base-number) !important;
      --syntax-highlight-boolean-color: var(--base-keyword) !important;
      --syntax-highlight-symbol-color: var(--base-keyword) !important;
      --syntax-highlight-comment-color: var(--base-comment) !important;
      --syntax-highlight-link-color: var(--base-accent) !important;
      --breakpoint-color: var(--base-accent) !important;
    }
    """

    private static let tabStrip = """
    body .tab-bar {
      --tab-bar-background: var(--base-toolbar) !important;
      --tab-item-light-border-color: transparent !important;
      --tab-item-medium-border-color: transparent !important;
      --tab-item-dark-border-color: transparent !important;
      background: var(--base-toolbar) !important;
    }
    body .tab-bar > .border.bottom { background-color: var(--base-divider) !important; }
    body .tab-bar > .border.top { background-color: transparent !important; }
    body .tab-bar > .tabs > .item {
      --tab-item-background: transparent !important;
      background: transparent !important;
      border-color: transparent !important;
      padding: 0 10px !important;
    }
    body .tab-bar > .tabs:not(.calculate-width) > .item:not(.pinned) { flex-grow: 0 !important; }
    body .tab-bar > .tabs > .item:not(.pinned) > .icon { display: none !important; }
    body .tab-bar > .tabs > .item > .name {
      margin-inline-start: 0 !important;
      font-size: 12px;
      color: var(--base-text-dim) !important;
    }
    body .tab-bar > .tabs > .item:not(.selected, .disabled):hover { background: var(--base-hover) !important; }
    body .tab-bar > .tabs > .item:not(.selected, .disabled):hover > .name { color: var(--base-text) !important; }
    body .tab-bar > .tabs > .item.selected { box-shadow: inset 0 -2px 0 var(--base-accent); }
    body .tab-bar > .tabs > .item.selected > .name { color: var(--base-accent) !important; }
    body .tab-bar > .tabs > .item.selected > .icon { opacity: 1 !important; }
    body .tab-bar .navigation-bar .item.divider { background-color: var(--base-divider) !important; }
    """

    private static let syntax = """
    .tree-outline.dom .html-tag, .syntax-highlighted .html-tag, .cm-s-default .cm-tag, .cm-s-default .cm-bracket { color: var(--base-tag) !important; }
    .tree-outline.dom .html-tag-name, .syntax-highlighted .html-tag-name { color: var(--base-tag) !important; }
    .tree-outline.dom .html-attribute-name, .syntax-highlighted .html-attribute-name, .cm-s-default .cm-m-xml.cm-attribute,
    .cm-s-default .cm-attribute { color: var(--base-attribute) !important; }
    .tree-outline.dom .html-attribute-value, .syntax-highlighted .html-attribute-value,
    .cm-s-default .cm-m-xml.cm-string { color: var(--base-value) !important; }
    .cm-s-default .cm-keyword, .cm-s-default .cm-atom, .syntax-highlighted .javascript-keyword { color: var(--base-keyword) !important; }
    .cm-s-default .cm-m-css.cm-property, .syntax-highlighted .css-property { color: var(--base-property) !important; }
    .cm-s-default .cm-comment, .syntax-highlighted .html-comment, .tree-outline.dom .html-comment { color: var(--base-comment) !important; }
    .tree-outline.dom li.selected .html-tag, .tree-outline.dom li.selected .html-tag-name,
    .tree-outline.dom li.selected .html-attribute-name, .tree-outline.dom li.selected .html-attribute-value { color: inherit !important; }
    """

    static let css = [palette, variables, tabStrip, syntax].joined(separator: "\n")
}
