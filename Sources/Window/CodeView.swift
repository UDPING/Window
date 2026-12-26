import AppKit

// Text storage stays plain. Temporary attributes never enter the saved bytes or undo stack.
final class CodeView: NSTextView {
    private var starts = [0]
    private var pendingIndex = true
    var highlight = false
    var newline = "\n"
    private var current = 0

    override func insertNewline(_ sender:Any?) {
        if newline == "\n" { super.insertNewline(sender) }
        else { insertText(newline,replacementRange:selectedRange()) }
    }

    override func didChangeText() {
        pendingIndex = true
        super.didChangeText()
        needsDisplay = true
    }

    private func rebuild() {
        guard pendingIndex else { return }
        pendingIndex = false
        starts.removeAll(keepingCapacity:true)
        starts.append(0)
        var carriage = false
        for (index,value) in string.utf16.enumerated() {
            if value == 10 && carriage { starts[starts.count-1] = index+1 }
            else if value == 10 || value == 13 { starts.append(index+1) }
            carriage = value == 13
        }
    }

    func position() -> String {
        rebuild()
        let index = selectedRange().location
        let line = lineIndex(index)
        if current != line { current = line; needsDisplay = true }
        return "Ln \(line+1)   Col \(index-starts[line]+1)"
    }

    private func lineIndex(_ index:Int) -> Int {
        var low = 0, high = starts.count
        while high-low > 1 {
            let mid = (low+high)/2
            if starts[mid] <= index { low = mid } else { high = mid }
        }
        return low
    }

    private static let rules:[(NSRegularExpression,NSColor)] = [
        (#"(?m)^[ \t]*[\w.\-]+(?=[ \t]*[:=])"#,NSColor(accentInk)),
        (#"(?m)^[ \t]*\[[^\r\n\]]+\]"#,NSColor.systemPurple.blended(withFraction:0.4,of:.white) ?? .white),
        (#"\b(?:true|false|null|[0-9]+)\b"#,NSColor.systemOrange),
        (#""[^"\r\n]*"|'[^'\r\n]*'"#,NSColor(srgbRed:0.59,green:0.85,blue:0.78,alpha:1)),
        (#"(?m)^[ \t]*(?:#|;|//)[^\r\n]*"#,NSColor(white:0.57,alpha:1))
    ].compactMap { pattern,color in
        guard let regex = try? NSRegularExpression(pattern:pattern) else { return nil }
        return (regex,color)
    }

    func tintCode() {
        guard highlight, let layoutManager else { return }
        let text = string
        let range = NSRange(location:0,length:text.utf16.count)
        layoutManager.removeTemporaryAttribute(.foregroundColor,forCharacterRange:range)
        // Avoid regex work on large dumps and minified assets.
        guard range.length < 65536 else { return }
        for (pattern,color) in Self.rules {
            pattern.enumerateMatches(in:text,range:range) { match,_,_ in
                if let match {
                    layoutManager.addTemporaryAttribute(.foregroundColor,value:color,forCharacterRange:match.range)
                }
            }
        }
    }

    override func draw(_ dirtyRect:NSRect) {
        NSGraphicsContext.saveGraphicsState()
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
        guard let layoutManager, let textContainer else { return }
        rebuild()
        let origin = textContainerOrigin
        let rect = dirtyRect.offsetBy(dx:-origin.x,dy:-origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect:rect,in:textContainer)
        let chars = layoutManager.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
        let first = lineIndex(chars.location)
        let font = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.regular)
        let count = (string as NSString).length
        for i in first..<starts.count {
            let start = starts[i]
            if start > NSMaxRange(chars) { break }
            let row:NSRect
            if start == count { row = layoutManager.extraLineFragmentRect }
            else {
                let glyph = layoutManager.glyphIndexForCharacter(at:start)
                row = layoutManager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
            }
            let num = String(i+1) as NSString
            let ink = i == current ? NSColor(accentInk) : NSColor(white:0.48,alpha:1)
            let attrs:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:ink]
            num.draw(at:NSPoint(x:54-num.size(withAttributes:attrs).width,y:origin.y+row.minY+2),withAttributes:attrs)
        }
    }
}
