import Foundation

// Numeric tests only. Never instantiate Brightness or Engine.
@main
struct WarmthTests {
    static func main() {
        func near(
            _ value: Double, _ expected: Double, tolerance: Double = 1e-10,
            line: UInt = #line
        ) {
            precondition(
                abs(value - expected) < tolerance,
                "Line \(line) expected \(expected), got \(value)")
        }

        // Verify both clamps, calibration knots and interpolation between them.
        near(Warmth.strength(6500), 0)
        near(Warmth.strength(2600), 0)
        near(Warmth.strength(2550), 0.034)
        near(Warmth.strength(2400), 0.158)
        near(Warmth.strength(2275), 0.300)
        near(Warmth.strength(2100), 0.570)
        near(Warmth.strength(1950), 0.845)
        near(Warmth.strength(1900), 0.940)
        near(Warmth.strength(1200), 0.940)

        // D65 and the two branches of the Kang (2002) approximation.
        near(Warmth.u(0.3127, 0.3290), 0.19783000664)
        near(Warmth.reference(1900), 0.31391534299)
        near(Warmth.reference(2222), 0.28849865383)
        near(Warmth.reference(2223), 0.28842818812)
        near(Warmth.reference(2600), 0.26675359200)
        near(Warmth.reference(1500), Warmth.reference(1900))
        near(Warmth.reference(3400), Warmth.reference(2600))
        near(Warmth.reference(2222.nextUp), Warmth.reference(2222), tolerance: 3e-6)

        // The observed 1940 K target is below the ceiling, the 1700 K target exceeds it.
        let ceiling = Warmth.reference(1900)
        precondition(Warmth.u(0.53381, 0.41275) < ceiling)
        precondition(Warmth.u(0.56078, 0.40417) > ceiling)
        precondition(Warmth.reference(1920) < ceiling)

        // Replay the accelerated 2041 K to 1937 K handoff. The measured
        // software target was already close to the warmest allowed value.
        let prior = Float(Warmth.strength(2040.671))
        let jump = Warmth.bounded(
            Warmth.strength(1936.714), previous: prior,
            x: 0.5321338772773743, y: 0.4103507995605469)
        precondition(jump >= prior && jump - prior < 0.02)
        precondition(Warmth.bounded(0.94, previous: -1, x: 0.3127, y: 0.329) <= 0.45)
        precondition(Warmth.bounded(0.94, previous: prior, x: 0.538917, y: 0.408157) == prior)
        precondition(Warmth.bounded(0.25, previous: prior, x: 0.538917, y: 0.408157) == 0.25)

        // Fractional temperatures occur throughout the solar ramp.
        for i in 19000..<26000 {
            let k = Double(i) / 10
            let strength = Warmth.strength(k)
            let reference = Warmth.reference(k)
            precondition((0...1).contains(strength) && reference.isFinite)
            precondition(strength > Warmth.strength(k + 0.1))
            precondition(reference > Warmth.reference(k + 0.1))
        }
        print("PASS  Strength interpolation, white points, limit and 7,000 fractional steps.")
    }
}
