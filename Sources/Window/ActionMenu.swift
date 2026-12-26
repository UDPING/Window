import SwiftUI

struct MenuChoice: Identifiable {
    let icon:String
    let title:String
    var selected = false
    var destructive = false
    let perform:()->Void
    var id:String { title }
}

struct ActionMenu:View {
    let items:[MenuChoice]
    @Binding var presented:Bool
    @State private var highlight:Int?
    @FocusState private var focused:Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body:some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing:2) {
                    ForEach(items.indices,id:\.self) { index in
                        let item = items[index]
                        if item.destructive { Divider().padding(.horizontal,9).padding(.vertical,4) }
                        Button { choose(index) } label: {
                            HStack(spacing:11) {
                                Image(systemName:item.icon).font(.system(size:13,weight:.medium)).frame(width:18)
                                    .foregroundStyle(item.destructive ? Color(red:1,green:0.46,blue:0.43) : Color(white:0.72))
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength:4)
                                if item.selected { Image(systemName:"checkmark").font(.caption.bold()).foregroundStyle(accentInk) }
                            }
                            .foregroundStyle(item.destructive ? Color(red:1,green:0.46,blue:0.43) : Color(white:0.94))
                            .padding(.horizontal,10).frame(height:33).contentShape(Rectangle())
                            .background {
                                if highlight == index {
                                    RoundedRectangle(cornerRadius:9)
                                        .fill(item.destructive ? Color.red.opacity(0.12) : Color.white.opacity(0.085))
                                }
                            }
                        }.buttonStyle(.plain).focusable(false).id(index)
                            .onHover { inside in
                                if inside { highlight = index }
                                else if highlight == index { highlight = nil }
                            }
                    }
                }.padding(7)
            }.scrollBounceBehavior(.basedOnSize)
                .frame(width:192,height:CGFloat(min(items.count,8))*35+12+(items.contains(where:{$0.destructive}) ? 11 : 0))
                .background(Color(white:0.135))
                .focusable().focusEffectDisabled().focused($focused)
                .onAppear { focused = true }
                .onKeyPress(.escape) { presented = false; return .handled }
                .onKeyPress(.return) { if let highlight { choose(highlight) }; return .handled }
                .onKeyPress(.downArrow) { step(1,scroll); return .handled }
                .onKeyPress(.upArrow) { step(-1,scroll); return .handled }
                .animation(reduce ? nil : .easeOut(duration:0.1),value:highlight)
        }
    }
    private func step(_ direction:Int,_ scroll:ScrollViewProxy) {
        guard !items.isEmpty else { return }
        let i = ((highlight ?? (direction == 1 ? -1 : 0))+direction+items.count)%items.count
        highlight = i
        scroll.scrollTo(i)
    }
    private func choose(_ i:Int) {
        guard items.indices.contains(i) else { return }
        let action = items[i].perform
        presented = false
        DispatchQueue.main.async { action() }
    }
}
