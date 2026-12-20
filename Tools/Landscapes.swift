import Foundation

// The shoreline is drawn once. The position of the light, sky, sea and
// windows change independently in each printing of the same view.
let drawing = try String(contentsOfFile: "Tools/Archipelago.svg", encoding: .utf8)
let out = URL(fileURLWithPath: CommandLine.arguments[1])

/// A palette for one solar phase. Its name must match the SVG layer and
/// SolarPhase raw value so the app can find both normal and muted artwork.
struct Light {
    let name: String
    let sky: String  // zenith, middle, horizon, cloud, distant island, headland
    let water: String  // horizon, foreground, reflection
    let shore: String  // light granite, shade, foliage, ink, sunlit needles
    let cabin: String  // gable, side wall, trim, glass, kitchen, side window
}

let phases = [
    Light(
        name: "Dawn",
        sky: "414761 ac7881 ffd097 ffd9ad ba8581 7c6577",
        water: "e6a680 655877 ffe8b7", shore: "bc8877 654e5b 3f3b4e 282638 856165",
        cabin: "af5040 713d40 f9d5a5 463746 ffd58a 463746"),
    Light(
        name: "Daylight",
        sky: "224862 78a4b9 d6ded8 fff4de 93abb1 658590",
        water: "87b2bf 386886 e2eee4", shore: "c2ac94 64747b 305654 183941 658066",
        cabin: "be4932 85392e fff2da 263e47 325462 273c43"),
    Light(
        name: "Evening",
        sky: "2b3654 8b7189 ffaf72 ffd09d b07976 715c72",
        water: "e29976 464360 ffd798", shore: "a56d60 514256 35324a 1c2033 655060",
        cabin: "ae4b34 713638 f3bc91 352940 ffd68a ffa75a"),
    Light(
        name: "Night",
        sky: "101a31 283d60 817c9b a7acc8 524f71 323959",
        water: "646485 172742 b7bcd1", shore: "505471 2b314c 202b42 10192e 36445b",
        cabin: "6f3840 442934 a39798 191e34 ffc473 191e34"),
]

func ink(_ hex: Substring, muted: Bool) -> String {
    if !muted { return "#" + hex }
    let value = Int(hex, radix: 16)!
    let rgb = [16, 8, 0].map { Double((value >> $0) & 255) }
    let gray = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
    return "#" + rgb.map { String(format: "%02x", Int((gray * 0.83 + $0 * 0.17).rounded())) }.joined()
}

let keys = """
    zenith middle horizon cloud distance cape
    bay sea glint
    granite shade foliage ink needles
    red wall trim glass kitchen lamp
    """.split(whereSeparator: { $0.isWhitespace })
var scenes: [String: Data] = [:]
for phase in phases {
    let palette = [phase.sky, phase.water, phase.shore, phase.cabin].joined(separator: " ").split(separator: " ")
    precondition(palette.count == keys.count)
    for muted in [false, true] {
        var svg = drawing
        for (key, color) in zip(keys, palette) {
            svg = svg.replacingOccurrences(of: "var(--\(key))", with: ink(color, muted: muted))
        }
        for item in phases {
            svg = svg.replacingOccurrences(of: "var(--\(item.name))", with: item.name == phase.name ? "1" : "0")
        }
        svg = svg.replacingOccurrences(of: "var(--light)", with: ink("fff1d2", muted: muted))
        precondition(!svg.contains("var("))
        scenes[phase.name + (muted ? "-Off" : "")] = Data(svg.utf8)
    }
}

// Compress the drawings together so the shared shoreline is stored only once.
let archive = try PropertyListEncoder().encode(scenes) as NSData
try archive.compressed(using: .lzma).write(to: out, options: .atomic)
