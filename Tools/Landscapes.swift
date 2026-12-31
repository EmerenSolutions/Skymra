import Foundation

// The shoreline is drawn once. The position of the light, sky, sea and
// windows change independently in each printing of the same view.
let drawing = try String(contentsOfFile: "Tools/Archipelago.svg", encoding: .utf8)
let out = URL(fileURLWithPath: CommandLine.arguments[1])

/// Named color stops shared by the renderer and the template archive.
struct Light {
    let name: String
    let sky: String  // zenith, middle, horizon, cloud, distant island, headland
    let water: String  // horizon, foreground, reflection
    let shore: String  // light granite, shade, foliage, ink, sunlit needles
    let cabin: String  // gable, side wall, trim, glass, kitchen, side window
}

let phases = [
    Light(
        name: "Blue",
        sky: "19294d 525f91 d19a94 cab5cb 756d90 484b71",
        water: "997e99 273963 ffc1a3", shore: "86667c 3b3957 2e304c 171c35 50495f",
        cabin: "933f40 572e40 e0aa91 252b44 ffc26b ff9b55"),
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
        sky: "080f24 162846 435778 7386a5 334664 223451",
        water: "344c6b 0b182f 9abadd", shore: "505471 2b314c 202b42 10192e 36445b",
        cabin: "6f3840 442934 a39798 191e34 ffc473 ed9045"),
]

let keys = """
    zenith middle horizon cloud distance cape
    bay sea glint
    granite shade foliage ink needles
    red wall trim glass kitchen lamp
    """.split(whereSeparator: { $0.isWhitespace })
// Store one template with compact palette stops. Never rasterize a
// sequence of frames or make a second set of muted resources.
var scenes = ["drawing": drawing, "keys": keys.joined(separator: " ")]
for phase in phases {
    let palette = [phase.sky, phase.water, phase.shore, phase.cabin].joined(separator: " ")
    precondition(palette.split(separator: " ").count == keys.count)
    scenes[phase.name] = palette
}
let archive = try PropertyListEncoder().encode(scenes) as NSData
try archive.compressed(using: .lzma).write(to: out, options: .atomic)
