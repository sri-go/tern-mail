import re
def r(p,*ab):
    s=open(p).read()
    for a,b in ab:
        assert s.count(a)>=1,(p,a); s=s.replace(a,b)
    open(p,'w').write(s)
r('ios/Tern/Look.swift',
('import SwiftUI\n','import SwiftUI\n\nlet softLines = UserDefaults.standard.integer(forKey: "lines")\n'),
('Looks.ColorChoice("line", 0x000000, 0x484542)','Looks.ColorChoice("line", [0x000000, 0xCFCBC4, 0x1A1A1A, 0xCFCBC4][softLines], [0x484542, 0x403D3A, 0x7A756E, 0x403D3A][softLines])'),
('static let line: CGFloat = 3','static let line: CGFloat = softLines == 0 ? 3 : 1'),
('static let edge: CGFloat = button > 40 ? 3 : 2','static let edge: CGFloat = softLines > 0 ? 1 : button > 40 ? 3 : 2'),
('''struct Rule: View {
    var body: some View {
        Rectangle()
            .fill(Color.line)''','''struct Rule: View {
    var day = false
    var body: some View {
        Rectangle()
            .fill(softLines == 3 && !day ? Color.clear : Color.line)'''),
('''struct Upright: View {
    var body: some View {
        Rectangle()
            .fill(Color.line)''','''struct Upright: View {
    var body: some View {
        Rectangle()
            .fill(softLines == 3 ? Color.wash : Color.line)'''),
('strokeBorder(filled ? Color.ink : Color.line, lineWidth: Look.edge)','strokeBorder(filled ? Color.ink : softLines == 3 ? Color.clear : Color.line, lineWidth: Look.edge)'),
('case .outlined: pressed ? .block : hovering ? .wash : .paper','case .outlined: pressed ? .block : hovering || softLines == 3 ? .wash : .paper'))
r('ios/Tern/Header.swift',('Rule().offset(y: line)','Rule(day: shown).offset(y: line)'))
r('ios/Mac/MacWindow.swift',('''                Rule()
                    .offset(y: Self.height''','''                Rule(day: true)
                    .offset(y: Self.height'''))
