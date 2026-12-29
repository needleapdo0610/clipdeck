# Clipdeck

A fast, local-first macOS horizontal clipboard drawer built with pure AppKit, Core Animation, SQLite FTS5, Apple Vision OCR, and a built-in read-only MCP server.

## Highlights

- **Bottom Horizontal Visual Drawer**: Non-activating floating panel anchored to whichever display holds the cursor, rendered with smoked Liquid Glass (NSGlassEffectView on macOS 26+ with dark HUD fallback) and a restrained Nord Frost palette.
- **120Hz / 165Hz Interruptible Motion**: Pure GPU CALayer spring slide-in/out that respects macOS Reduce Motion.
- **Type-Aware Cards**: Dedicated visual cards for syntax-highlighted code (JSON, Swift, TypeScript, Python, Rust, Go, SQL, Shell, HTML, CSS), live color swatches (hex/rgb/hsl), links, cached image thumbnails, files, and plain text.
- **Millisecond Search + Offline Screenshot OCR**: SQLite3 WAL + FTS5 full-text search across clipboard text, titles, hosts, source apps, and offline Apple Vision OCR text (Traditional Chinese, Simplified Chinese, English).
- **Drag and Drop**: Drag any card out of the drawer after a short press. The drag preview stays upright, the source card becomes a dimmed placeholder, and the drawer fades while the pointer is outside so it does not cover the drop target. A cancelled drag restores the drawer; a successful drop outside dismisses it. Drop a card onto a pinboard pill to pin it. Drop files, images, GIFs, links, or text onto the drawer to import them, or onto a pinboard pill to import and pin in one step.
- **MEMES and GIFs**: Copied or dropped images and animated GIFs are stored as real files under Application Support/Clipdeck/Media, keeping the original GIF bytes instead of flattening them to PNG. GIF cards show a GIF badge and animate in the preview. Pasting or dragging a GIF writes both the stored .gif file URL and com.compuserve.gif data. The built-in MEMES pinboard sits beside ALL and SNIPPETS and is kept across history pruning. A GIF filter sits between Image and Color.
- **Editable Pinboards**: Right-click a pinboard pill to rename, move, recolor, or delete it, including SNIPPETS and MEMES. The Edit button beside + opens a pinboard manager with reorder buttons, delete, and an inline add field. ALL stays first and cannot be removed. Deleted default pinboards are not recreated on the next launch. Deleting a pinboard unlinks its clips and leaves clipboard history intact.
- **Pinboards**: Organize frequently used snippets, commands, and color tokens into permanent tabs that are never pruned by history limits. ⇧⌘N creates a pinboard. Inside a pinboard, drag a card onto another card to reorder, or right-click for **Move Left**, **Move Right**, and **Move to Pinboard**; the order is saved. New items are added at the front.
- **Multi-select**: ⌘-click toggles a card, ⇧-click selects a range, ⇧← / ⇧→ extend the selection, and ⌘A selects every card in the tab. Paste or copy several text, code, link, or color clips as one text joined by line breaks (with formatting when every clip has it); several images or files are written as separate items. When text and media are mixed, only the text is pasted and a notice says so. Delete removes every selected clip, and one ⌘Z brings them all back. The right-click menu adds or removes all of them from a pinboard at once. Esc clears the selection.
- **Titles & Keywords (⌘R)**: Give any clip a custom title and keywords so you remember what a saved meme, link, or snippet is for. The title replaces the type label on the card, and keywords show as a row of small chips. Click the card's badge (type label or title) or its chips, choose **Rename & Keywords…** from the right-click menu, or press ⌘R to edit; in a pinboard tab, hovering an unlabeled card offers **＋ Add title**. Separate keywords with commas (including ， and 、) or spaces. Search in the current tab matches titles and keywords (case-insensitive, including Chinese substrings) and lists those matches first. Items in a pinboard are separate copies, so their titles are found in that pinboard's tab; through the MCP server, use `search_clipboard` for history and `get_pinboard_items` with a `query` for a pinboard.
- **Rich Text**: Text, code, and link clips keep the RTF and HTML they were copied with (up to 512 KB each; larger formatting falls back to plain text). HTML is stored without scripts, embedded frames, event handlers, or remote image sources. Paste, copy, and drag write the formatting back; plain-text paste, or **Paste as plain text by default** in Settings, writes only the text.
- **Create and Edit Clips (⌘N, ⌘E)**: The + button or ⌘N opens an editor for a new text or link clip, added to the current pinboard when one is open. ⌘E or **Edit** in a card's menu edits text, code, and links in place, with bold, italic, underline, and link formatting for text. Color clips open a color editor with a swatch, the system color panel, an eyedropper, and a HEX field. Invalid input is reported inline and keeps your draft. ⌘Z undoes an edit.
- **Developer Transforms (⌘K)**: Pretty-print/minify JSON, strip URL tracking parameters, URL encode/decode, Base64 encode/decode, whitespace normalization, and case conversions with live previews.
- **Privacy First**: Automatically ignores concealed/transient pasteboard types (org.nspasteboard.ConcealedType, etc.) and password managers (1Password, Keychain Access, Bitwarden, KeePassXC, Dashlane, LastPass), with optional preview masking for API keys and Bearer tokens. Zero cloud sync, zero telemetry.
- **Built-in Local MCP Server (clipdeck-mcp)**: Read-only stdio JSON-RPC 2.0 server so Claude Code or Codex can search recent clips and pinboards locally.

## Screenshots and OCR

Use the camera button in the drawer or the menu bar menu to capture a region, a window, a scrolling area, or text. Region and window captures enter history and open the annotation editor. Scrolling Capture lets you select an area, scroll manually or use Auto Scroll, capture additional frames, and stitch them into a long image. Auto Scroll requires Accessibility access. macOS also requires Screen Recording permission for screenshots.

During region, OCR, and scrolling selection, press Z to cycle fullscreen zoom between 1×, 2×, and 4×. Use WASD or the arrow keys to nudge by one pixel (hold Shift for ten pixels), before or after anchoring a selection. Press Return or Space to anchor or confirm, and Escape to cancel.

Quick OCR captures an area and copies recognized text and QR payloads. Image cards and Quick Preview offer **Copy Text (OCR)**; the annotation editor also has an OCR action. Recognized text is copied and indexed in history.

The floating annotation editor includes arrows, lines, shapes, pen, highlighter, spotlight, pixelation, blur, erase, text, numbered steps, crop, a pixel ruler, and a color eyedropper. Choose a palette color and stroke width, rotate the output, or add a backdrop. Copy adds the rendered image to history as a separate clip; Save uses the filename template and selected folder, or asks where to save. Pin opens a floating image window; use the scroll wheel to change its opacity, Command-C to copy, or Escape or double-click to close it.

In Settings, enable or disable the four screenshot shortcuts and click a shortcut to record a new one. Press Delete while recording to clear it; conflicts are reported inline. Reset Defaults restores the original shortcuts. You can also choose a default save folder and edit the filename template. Templates support date and time tokens including `%Y`, `%m`, `%d`, `%H`, `%M`, and `%S`.

- **Search & Filters**: Global search across history and pinboards, combinable type/app/date filter chips, suggested filters & recent searches, `⌘F` / `Tab` keyboard search flow, and `⌘G` Jump to Original.

- **Sequential Paste Queue**: Copy multiple items into a floating Liquid Glass queue (`⌥⇧⌘V`), paste sequentially with `⌘V`, reorder, reverse, undo, double-click to paste any item, or Paste All with plain-text toggle.

- **Quick Preview & Sharing**: Quick Look for PDFs/files, AVKit audio/video playback, missing-file fallback, opt-in link metadata previews, non-persistent in-app web preview, Rename/Pin/System Share actions, and Continuity Camera scan import.

- **Privacy Controls**: Timed pause (5m/15m/1h/indefinite with wake-aware auto-resume), separate confidential & transient content toggles, app picker + Apple Passwords default exclusion with bundle-ID validation, and Hide During Screen Sharing.

- **Locked Pinboards**: Lock pinboards behind Touch ID / password fallback with CryptoKit AES-GCM encryption, Keychain key storage, central exclusion from history/search/MCP, Copy vs Move confirmation, and 3-minute idle + sleep/screen-lock auto-lock.

- **Resizable Drawer & Setup**: Top-edge drag handle with persisted display-clamped height and compact threshold, plus first-run setup & macOS-version-aware permission guidance.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| ⇧⌘V | Toggle Clipdeck drawer (customizable; press again to cycle pinboards if enabled) |
| ⇧⌘2 | Region capture |
| ⇧⌘3 | Window capture |
| ⌥⇧⌘S | Scrolling capture |
| ⌥⇧⌘O | Quick OCR capture |
| ⇧⌘L | Translate selected text in place |
| ⌥⇧⌘L | Show the translation in a card without replacing |
| Type anything | Live filter clips and screenshot OCR text |
| ← / → | Navigate cards |
| ⌘↑ / ⌘↓ | Jump to the first / last card |
| ⌘← / ⌘→ | Previous / next pinboard (wraps around, including All) |
| ⌘-click / ⇧-click | Add or remove a card from the selection / select a range |
| ⇧← / ⇧→ | Extend the selection left / right |
| ⌘A | Select every card in the current tab |
| ⏎ | Paste selected clip into previous app |
| ⇧⏎ | Paste as plain text |
| ⌘1 – ⌘9 | Direct paste one of the first 9 cards |
| ⇧⌘1 – ⇧⌘9 | Paste one of the first 9 cards as plain text (⇧⌘2 and ⇧⌘3 trigger the capture shortcuts while those are enabled) |
| ⌘O | Open the selected link, file, or image |
| Space | Toggle Quick Preview sheet |
| ⌘K | Open Transform & Paste popover |
| ⌘R | Edit the selected clip's title and keywords |
| ⌘N | Create a new text or link clip |
| ⇧⌘N | Create a new pinboard |
| ⌘E | Edit the selected text, code, link, or color clip in place |
| ⌘Z | Undo the last deletion, title edit, or content edit |
| ⌫ / ⌘⌫ | Delete the selected clip or clips |
| Esc / Click outside | Dismiss immediately |

In Settings → General you can record a different opening shortcut, choose the modifier for numbered paste (⌘, ⌥, or ⌃) and for plain-text paste (⇧, ⌥, or ⌃; it also applies to ⏎), and choose whether selecting a clip pastes into the active app or only copies it to the clipboard. Without Accessibility access, Clipdeck copies the clip and shows a reminder instead of pasting. Right-click or Control-click the menu bar icon for its menu. The menu bar icon can be hidden once an opening shortcut is set; launching Clipdeck again opens the drawer.

## Translate Selection

Select text in any app and press ⇧⌘L to replace it in place with its translation. When the selected text is not editable (web pages, sent messages, PDFs) or Clipdeck cannot tell, the translation appears in a card next to the selection instead of being pasted. Holding ⌥ with the shortcut (⌥⇧⌘L) always shows the card, even for editable text. The card keeps the same line breaks, bullets and indentation, and its text can be selected. It floats above other windows on every Space, can be dragged by its header or any area outside the text, and stays where it was dropped. It closes only with Esc (while the card is focused or the pointer is over it) or with the × button; clicking elsewhere does not close it. A new translation replaces the open card and keeps its position. The card header shows the direction, with a swap button to translate the other way, plus Copy, Replace (when the target may accept edits) and Show original. The language pair is set in Settings (English ↔ Traditional Chinese by default), and the direction is detected automatically. Line breaks, blank lines, indentation, and list or heading markers are kept exactly; ticket IDs, pull request references, URLs, code, file names, versions, and dates are left unchanged, and Latin-script names inside Chinese text stay as written. Rich text keeps bold, links, and other styling where possible. Translation runs on this Mac with Apple's on-device Translation framework by default; if a language pack is missing, a small notice explains how to download it. Settings can optionally use an OpenAI-compatible endpoint, Anthropic, or Gemini instead, with the API key stored in the Keychain; if the provider fails or takes more than 8 seconds, Clipdeck falls back to on-device translation. The shortcut can be changed or cleared in Settings. Translation needs Accessibility access and is disabled in password fields.

## Build & Install

Requirements: macOS 15+ (Liquid Glass uses NSGlassEffectView on macOS 26+), Apple Silicon or Intel, Swift 6 / Command Line Tools.

\`\`\`bash
# Run unit tests
swift test --disable-sandbox

# Build & install /Applications/Clipdeck.app (includes clipdeck-mcp)
chmod +x build.sh
./build.sh

# Launch
open /Applications/Clipdeck.app
\`\`\`

For direct auto-paste (⌘V injection into the previous app), grant Accessibility permission to Clipdeck in System Settings -> Privacy & Security -> Accessibility. Without Accessibility permission, Clipdeck still copies selected items to the system pasteboard cleanly.

## Local MCP Setup (Claude Code / Codex)

Add the bundled read-only clipdeck-mcp binary to your MCP client configuration:

\`\`\`json
{
  "mcpServers": {
    "clipdeck": {
      "command": "/Applications/Clipdeck.app/Contents/MacOS/clipdeck-mcp"
    }
  }
}
\`\`\`

Available read-only tools:
- search_clipboard — Full-text search across history, screenshot OCR text, and clip titles and keywords
- get_recent_clips — Fetch the most recent clipboard entries
- list_pinboards — List user pinboards
- get_pinboard_items — Retrieve clips saved in a pinboard, optionally filtered by a `query`

## Clean-Room Acknowledgements

Clipdeck is a clean-room implementation written from scratch under the MIT License. Its concepts and aesthetic direction were inspired by:

- [p0deje/Maccy](https://github.com/p0deje/Maccy) (MIT) — macOS pasteboard monitoring, concealed-type privacy conventions, and non-activating paste ergonomics.
- [hasanjafri/Mimer](https://github.com/hasanjafri/Mimer) (MIT) — developer-focused content classification, quick transforms, and secret preview masking ideas.
- [Javis603/token-monitor](https://github.com/Javis603/token-monitor) — smoked glass surface aesthetic, restrained Nord Frost typography, and floating capsule tab design language.

## License

MIT — see [LICENSE](LICENSE).

## Code Shot

Right-click the status-bar icon and choose **New Code Shot** to turn clipboard text into a code image. Edit the code, choose a language and theme, and adjust the backdrop, padding, line numbers, and window frame. Use **Edit code** to change the text. Pasted text is tidied automatically: common indentation is removed, tabs become spaces, and extra blank lines are collapsed. Long code lines wrap with a hanging indent. Plain prose, including Chinese, keeps the line breaks you typed and only wraps lines that are too long. Structured notes, such as a standup with section headings and bullet lists, are detected automatically and typeset as a document with headings, bullets, and highlighted ticket and pull request references. The window title defaults to the app the text was selected in, or stays blank when there is none, and the theme, backdrop, padding, line numbers, and window frame you choose are remembered the next time Code Shot opens. Copy (⌘C) adds the PNG to your clipboard and history and closes the window; Save PNG (⌘S) exports it, and Annotate opens it in the annotation editor. The image is rendered at 2× resolution.

- **AI & MCP**: MCP get_clip_image tool with size limits and locked/excluded enforcement, per-client Keychain MCP tokens with optional write tools and immediate revocation, macOS Writing Tools + on-device Foundation Models writing preview, and opt-in local context-aware suggestions.

- **System Automation, Diagnostics & Updates**: Local clipdeck-cli (recent, add, pin — usable from macOS Shortcuts via Run Shell Script; SwiftPM builds do not generate Xcode App Intents metadata), menu bar Start Diagnostics / Stop and Copy Diagnostics (excluding clipboard content), and opt-in daily GitHub release update checks with signature verification.
