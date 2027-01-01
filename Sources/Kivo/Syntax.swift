import Foundation

public struct KivoError: Error {
    public let code: String
    public let phase: String
    public let message: String
    public let start: Int?
    public let end: Int?
    init(_ code: String, _ phase: String, _ message: String, _ start: Int? = nil, _ end: Int? = nil) {
        self.code = code; self.phase = phase; self.message = message; self.start = start; self.end = end
    }
}
public struct Limits {
    public var sourceBytes = 1 << 20, nesting = 128, tokens = 100000, visits = 100000
    public var expansionBytes = 8 << 20, numericDigits = 4096, decimalExponent = 10000
    public var commentDepth = 64, importedDocuments = 256, importDepth = 32
    public var aggregateBytes = 8 << 20, aggregateTokens = 800000
    public var patternLength = 4096, patternRepetition = 1000, patternWork = 1000000, schemaApplications = 100000
    public init() {}
}
struct Token {
    let kind: String, raw: String, text: String
    let start: Int, end: Int
}
enum Syntax {
    static let ranges: ([ClosedRange<UInt32>], [ClosedRange<UInt32>]) = {
        let url = Bundle.module.url(forResource: "xid-ranges", withExtension: "json")!
        let data = try! Data(contentsOf: url)
        let root = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        func read(_ key: String) -> [ClosedRange<UInt32>] {
            (root[key] as! [[NSNumber]]).map { $0[0].uint32Value...$0[1].uint32Value }
        }
        return (read("XID_Start"), read("XID_Continue"))
    }()
    static func inside(_ cp: UInt32, _ ranges: [ClosedRange<UInt32>]) -> Bool {
        var l = 0, h = ranges.count
        while l < h { let m = (l+h)/2; if ranges[m].upperBound < cp { l=m+1 } else { h=m } }
        return l < ranges.count && ranges[l].contains(cp)
    }
    static func start(_ c: Unicode.Scalar) -> Bool { c == "_" || inside(c.value, ranges.0) }
    static func more(_ c: Unicode.Scalar) -> Bool { c == "_" || c == "-" || inside(c.value, ranges.1) }
    static func name(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, start(first) else { return false }
        return s.unicodeScalars.dropFirst().allSatisfy(more)
    }
    static let number = try! NSRegularExpression(pattern: #"^[+-]?(?:0[xX][0-9a-fA-F](?:_?[0-9a-fA-F])*|0[bB][01](?:_?[01])*|0[oO][0-7](?:_?[0-7])*|(?:0|[1-9](?:_?[0-9])*)(?:\.[0-9](?:_?[0-9])*)?(?:[eE][+-]?[0-9](?:_?[0-9])*)?)$"#)
    static func scan(_ source: String, _ limits: Limits) throws -> [Token] {
        guard source.utf8.count <= limits.sourceBytes else { throw KivoError("RESOURCE","lex","source limit exceeded") }
        let s = Array(source.unicodeScalars); var i = 0, count = 0, out: [Token] = []
        func sub(_ a: Int, _ b: Int) -> String { String(String.UnicodeScalarView(s[a..<b])) }
        func at(_ x: String) -> Bool {
            let a=Array(x.unicodeScalars);return i+a.count <= s.count && s[i..<(i+a.count)].elementsEqual(a)
        }
        func bytes(_ p: Int) -> Int { sub(0,p).utf8.count }
        func bad(_ a: Int, _ b: Int, _ message: String) -> KivoError { KivoError("SYNTAX","lex",message,bytes(a),bytes(b)) }
        func add(_ k: String, _ a: Int, _ text: String? = nil) throws {
            if !["nl","comment","end"].contains(k) { count += 1; if count > limits.tokens { throw KivoError("RESOURCE","lex","token limit exceeded") } }
            let raw=sub(a,i);out.append(Token(kind:k,raw:raw,text:text ?? raw,start:a,end:i))
        }
        func hex(_ a: Int) throws -> UInt32 {
            guard i+4 <= s.count, let n=UInt32(sub(i,i+4),radix:16) else { throw bad(a,i,"invalid Unicode escape") }
            i += 4;return n
        }
        if s.first == "\u{feff}" { i=1 }
        while i < s.count {
            let a=i, c=s[i]
            if c == " " || c == "\t" { i+=1;continue }
            if c == "\n" || at("\r\n") { i += c == "\r" ? 2 : 1;try add("nl",a);continue }
            if c == "#" || at("//") {
                while i<s.count && s[i] != "\r" && s[i] != "\n" { i+=1 };try add("comment",a);continue
            }
            if at("/*") {
                i+=2;var depth=1
                while i<s.count && depth>0 {
                    if at("/*") { i+=2;depth+=1;if depth>limits.commentDepth { throw KivoError("RESOURCE","lex","comment depth exceeded") } }
                    else if at("*/") { i+=2;depth-=1 } else { i+=1 }
                }
                if depth>0 { throw bad(a,i,"unclosed comment") };try add("comment",a);continue
            }
            if c == "\"" || c == "'" {
                let multi=i+2<s.count && s[i+1]==c && s[i+2]==c
                let delimiter=String(repeating:String(c),count:multi ? 3 : 1)
                i += multi ? 3 : 1;var value=""
                while i<s.count && !at(delimiter) {
                    let x=s[i];i+=1
                    if !multi && x.value<32 { throw bad(i-1,i,"control in string") }
                    if c == "\"" && x == "\\" {
                        if i>=s.count { throw bad(a,i,"unclosed string") }
                        let e=s[i];i+=1
                        if e == "u" {
                            var n=try hex(a)
                            if n>=0xd800 && n<=0xdbff {
                                if !at("\\u") { throw bad(a,i,"unpaired surrogate") };i+=2
                                let lo=try hex(a);if lo<0xdc00 || lo>0xdfff { throw bad(a,i,"unpaired surrogate") }
                                n=0x10000+((n-0xd800)<<10)+lo-0xdc00
                            }
                            guard let scalar=Unicode.Scalar(n) else { throw bad(a,i,"invalid Unicode scalar") }
                            value.unicodeScalars.append(scalar);continue
                        }
                        let escapes: [Unicode.Scalar:Unicode.Scalar] = ["\"":"\"","\\":"\\","/":"/","b":"\u{8}","f":"\u{c}","n":"\n","r":"\r","t":"\t"]
                        guard let y=escapes[e] else { throw bad(i-2,i,"invalid escape") };value.unicodeScalars.append(y)
                    } else { value.unicodeScalars.append(x) }
                }
                if i>=s.count { throw bad(a,i,"unclosed string") };i+=multi ? 3 : 1
                try add(multi ? "multi" : "str",a,value);continue
            }
            if at(":=") || at("...") { let k=at(":=") ? ":=" : "...";i+=k.count;try add(k,a);continue }
            if "{}[]()=,;@$:.".unicodeScalars.contains(c) { i+=1;try add(String(c),a);continue }
            if start(c) {
                i+=1;while i<s.count && more(s[i]) { i+=1 };try add("id",a);continue
            }
            if c.value>=48 && c.value<=57 || c=="+" || c=="-" {
                i+=1
                while i<s.count && (s[i].isASCII && (CharacterSet.alphanumerics.contains(s[i]) || "_.+-".unicodeScalars.contains(s[i]))) { i+=1 }
                let raw=sub(a,i), ns=raw as NSString
                if number.firstMatch(in:raw,range:NSRange(location:0,length:ns.length)) == nil { throw bad(a,i,"invalid number") }
                let clean=raw.replacingOccurrences(of:"_",with:"").trimmingCharacters(in:CharacterSet(charactersIn:"+-"))
                let radix=clean.lowercased().hasPrefix("0x") || clean.lowercased().hasPrefix("0o") || clean.lowercased().hasPrefix("0b")
                let digits=radix ? clean.count-2 : clean.utf8.filter { $0>=48 && $0<=57 }.count
                let exp=radix ? nil : clean.lowercased().components(separatedBy:"e").dropFirst().first
                if digits>limits.numericDigits || exp != nil && (Int(exp!) == nil || abs(Int(exp!)!)>limits.decimalExponent) {
                    throw KivoError("RESOURCE","lex","numeric limit exceeded")
                }
                try add("num",a);continue
            }
            throw bad(a,a+1,"unexpected character")
        }
        try add("end",i,"");return out
    }
}
