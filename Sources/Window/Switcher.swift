import SwiftUI

struct Switcher: View {
    @ObservedObject var model: Workspace
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focus:Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    struct Choice: Identifiable {
        let id:String
        let icon:String
        let title:String
        let detail:String
        let run:()->Void
    }
    var choices:[Choice] {
        var all = model.sessions.map { s in
            Choice(id:s.id.uuidString,icon:s.browser == nil ? "terminal" : "folder",title:s.title,detail:"Switch session") { model.active = s.id }
        }
        for tab in model.drafts {
            if let draft = tab.browser?.document {
                all.insert(Choice(id:"draft"+tab.id.uuidString,icon:"doc.badge.clock",title:draft.source.name,detail:"Unsaved · "+tab.title) { model.recover(tab) },at:0)
            }
        }
        for h in model.hosts {
            all.append(Choice(id:h.id.uuidString,icon:"terminal",title:h.title,detail:"SSH · "+h.endpoint) { model.open(h) })
            all.append(Choice(id:"files"+h.id.uuidString,icon:"folder",title:h.title,detail:"SFTP · "+h.endpoint) { model.open(h,files:true) })
        }
        all.append(Choice(id:"shell",icon:"terminal",title:"Local shell",detail:"⌘ T") { model.open() })
        all.append(Choice(id:"create",icon:"plus",title:"New host",detail:"⌘ N") { model.editing = Host() })
        all.append(Choice(id:"home",icon:"square.grid.2x2",title:"Hosts",detail:"⌘ 1") { model.select("All hosts") })
        if query.isEmpty { return all }
        var list = all.filter { ($0.title+" "+$0.detail).localizedCaseInsensitiveContains(query) }
        if let h = Host.destination(query) {
            list.append(Choice(id:"ssh",icon:"arrow.up.right",title:h.endpoint,detail:"Connect SSH") { model.open(h) })
            list.append(Choice(id:"sftp",icon:"folder",title:h.endpoint,detail:"Browse SFTP") { model.open(h,files:true) })
            list.append(Choice(id:"save",icon:"plus",title:h.endpoint,detail:"Save host") { model.editing = h })
        }
        return list
    }

    var body: some View {
        let list = choices
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a session or enter user@host",text:$query)
                    .font(.system(size:16)).textFieldStyle(.plain).focused($focus).tint(accentInk)
                    .onChange(of:query) { selected = 0 }
                    .onSubmit { if list.indices.contains(selected) { perform(list[selected]) } }
                    .onKeyPress(.downArrow) { selected = min(max(0,list.count-1),selected+1); return .handled }
                    .onKeyPress(.upArrow) { selected = max(0,selected-1); return .handled }
                Button { model.switching = false } label: { Shortcut(key:"esc") }.buttonStyle(.plain)
            }.padding(.horizontal,20).frame(height:60)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:2) {
                        if list.isEmpty { Text("No matches").foregroundStyle(.secondary).padding() }
                        ForEach(Array(list.enumerated()),id:\.element.id) { i,choice in
                            Button { perform(choice) } label: {
                                HStack(spacing:12) {
                                    Image(systemName:choice.icon).frame(width:18).foregroundStyle(selected == i ? accentInk : .secondary)
                                    Text(choice.title)
                                    Spacer()
                                    Text(choice.detail).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).padding(.horizontal,12).frame(height:38)
                                    .contentShape(Rectangle())
                                    .background(.white.opacity(selected == i ? 0.09 : 0),in:RoundedRectangle(cornerRadius:8))
                            }.buttonStyle(.plain).id(i).onHover { if $0 { selected = i } }
                        }
                    }.padding(8)
                }.frame(height:CGFloat(min(7,max(1,list.count)))*40+16)
                    .onChange(of:selected) { proxy.scrollTo(selected) }
                    .onChange(of:list.count) { selected = min(selected,max(list.count-1,0)) }
            }
        }.frame(width:540).background(Color(white:0.135),in:RoundedRectangle(cornerRadius:17))
            .overlay(RoundedRectangle(cornerRadius:17).stroke(.white.opacity(0.14)))
            .shadow(color:.black.opacity(0.42),radius:35,y:18)
            .onAppear { focus = true }.onExitCommand { model.switching = false }
    }
    func perform(_ choice:Choice) { model.switching = false; choice.run() }
}
