import SwiftUI

extension Color {
    init(_ rgb: UInt32, _ opacity: Double = 1) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255, opacity: opacity)
    }
}

/// A small coastal evening, drawn in a fixed coordinate system at the display's native resolution.
struct HarborArt: View {
    var icon = false
    var body: some View {
        Canvas { context, size in
            let w: CGFloat = icon ? 158 : 344
            context.scaleBy(x: size.width / w, y: size.height / 158)
            if icon { context.translateBy(x: -185, y: 0) }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
            func shape(_ points: [CGPoint]) -> Path {
                var path = Path()
                path.addLines(points)
                path.closeSubpath()
                return path
            }
            func poly(_ pts: [CGPoint], _ color: Color) { context.fill(shape(pts), with: .color(color)) }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ thickness: CGFloat = 1) {
                var path = Path()
                path.move(to:a); path.addLine(to:b)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth:thickness,lineCap:.round))
            }
            func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ color:Color) {
                context.fill(Path(CGRect(x:x,y:y,width:w,height:h)),with:.color(color))
            }
            func sun(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat,_ color:Color) {
                context.fill(Path(ellipseIn:CGRect(x:x-r,y:y-r,width:r*2,height:r*2)),with:.color(color))
            }
            func glow(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat,_ color:Color) {
                context.fill(Path(CGRect(x:x-radius,y:y-radius,width:radius*2,height:radius*2)),
                             with:.radialGradient(Gradient(colors:[color,color.opacity(0)]),
                                                  center:p(x,y),startRadius:0,endRadius:radius))
            }
            let sky = Gradient(colors:[Color(0x13354C),Color(0x356981),Color(0xEB9E83)])
            context.fill(Path(CGRect(x:0,y:0,width:344,height:109)),
                         with:.linearGradient(sky,startPoint:p(140,0),endPoint:p(164,115)))
            glow(223,89,83,Color(0xFFAD78,0.94))
            for i in 0..<36 {
                sun(CGFloat((i*71+33)%344),CGFloat((i*13+5)%49),i%5==0 ? 0.84 : 0.45,
                    .white.opacity(i%2==0 ? 0.68 : 0.35))
            }
            sun(224,89,15,Color(0xFFE2A9))
            poly([p(0,93),p(37,96),p(79,88),p(107,93),p(137,86),p(155,89),p(180,83),p(193,85),
                  p(214,99),p(229,106),p(0,110)],Color(0x56677A))
            poly([p(344,76),p(327,83),p(319,90),p(302,91),p(286,96),p(268,92),p(242,103),p(227,106),p(344,110)],Color(0x465875))
            poly([p(0,92),p(48,89),p(87,84),p(131,98),p(162,92),p(181,98),p(207,107),p(0,114)],Color(0x264C60))
            context.fill(Path(CGRect(x:0,y:106,width:344,height:53)),
                         with:.linearGradient(Gradient(colors:[Color(0x5494A0),Color(0x19435B),Color(0x102F47)]),
                                              startPoint:p(0,106),endPoint:p(0,158)))
            for i in 0..<86 {
                let x = CGFloat((i*71+5)%344)
                let y = CGFloat((i*19+2)%49+107)
                line(p(x,y),p(x+CGFloat(i%15+3),y),Color(0xA1E8DC,0.26),0.7)
            }
            for i in 0..<23 {
                let x = CGFloat(208+(i*17)%25)
                let y = CGFloat(107+i*2)
                line(p(x,y),p(x+CGFloat(5+(i*7)%23),y),Color(0xFFD397,0.9-Double(i)*0.036),1.1)
            }
            let ink = Color(0x102A40)
            poly([p(237,133),p(258,124),p(265,112),p(277,108),p(277,102),p(304,97),p(320,105),
                  p(344,109),p(344,158),p(263,158),p(268,149),p(251,140),p(225,143)],ink)
            poly([p(248,130),p(259,123),p(266,113),p(278,108),p(278,103),p(303,98),p(287,107),
                  p(276,113),p(269,116),p(261,127)],Color(0xCE886B))
            poly([p(302,99),p(321,107),p(344,109),p(344,116),p(321,110),p(313,121),p(315,109)],Color(0x275467))
            // Beacon, painted masonry and keeper's cottage.
            let ivory=Color(0xFFECD0), red=Color(0xEA7254)
            poly([p(281,55),p(293,55),p(301,101),p(274,103)],ivory)
            poly([p(279,69),p(295,69),p(297,80),p(277,80)],red)
            poly([p(288,55),p(293,55),p(301,101),p(290,102)],Color(0x12304B,0.45))
            box(282,89,5,13,ink); box(284,61,2,4,ink)
            box(276,52,22,4,ink); box(279,39,16,14,ink); box(281,41,12,10,Color(0xFFC767))
            box(286,40,1,12,ivory)
            line(p(287,28),p(287,33),ink,1.5)
            poly([p(275,39),p(287,31),p(299,39)],red)
            box(298,90,18,13,ivory)
            poly([p(295,91),p(302,82),p(313,82),p(319,91)],red)
            box(301,94,4,5,Color(0xF9A548)); box(309,94,4,9,ink)
            let beam = shape([p(285,44),p(112,17),p(98,78),p(285,48)])
            context.fill(beam,with:.linearGradient(Gradient(colors:[Color(0xFFE49C,0.72),Color(0xFFE49C,0)]),
                                                  startPoint:p(285,46),endPoint:p(135,46)))
            glow(285,46,28,Color(0xFFE48A,0.64)); sun(285,46,3.7,Color(0xFFF7C9))
            for (x,y) in [(201,54),(191,60),(217,51)] {
                let a=CGFloat(x),b=CGFloat(y)
                line(p(a-3,b-1),p(a,b+1),ink,1.2); line(p(a,b+1),p(a+4,b-2),ink,1.2)
            }
            if !icon {
                let shade = Gradient(colors:[Color(0x102D41,0.96),Color(0x102D41,0.70),Color(0x102D41,0)])
                context.fill(Path(CGRect(x:0,y:0,width:209,height:158)),
                             with:.linearGradient(shade,startPoint:p(0,0),endPoint:p(209,0)))
            }
        }.accessibilityHidden(true)
    }
}
