import AppKit

// The cat in docs/media/usb-cat.png, redrawn as articulated ink paths in the
// 1254-point space of the illustration. No bitmap deformation or captured input.
enum USBCat {
    static let period: CGFloat = 3
    static func render(in box: CGRect, seconds: CGFloat,
                       context g: CGContext = NSGraphicsContext.current!.cgContext,
                       ink: CGColor = NSColor(white: 0.012, alpha: 1).cgColor,
                       paper: CGColor = NSColor.white.cgColor) {
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x:box.minX, y:box.minY)
        g.scaleBy(x:box.width/1254, y:box.height/1254)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        let t = seconds.truncatingRemainder(dividingBy: period)
        let phase = 2 * CGFloat.pi * t / period

        func ramp(_ a: CGFloat,_ b: CGFloat) -> CGFloat {
            let x = min(1,max(0,(t-a)/(b-a)))
            return x*x*(3-2*x)
        }
        func arc(_ a: CGFloat,_ b: CGFloat) -> CGFloat {
            let u = min(1,max(0,(t-a)/(b-a)))
            return 4*u*(1-u)
        }
        let swing = ramp(0.08,0.44) - ramp(0.44,0.68)
        let reach = ramp(0.46,0.73) - ramp(0.73,1.16)
        let tap = ramp(1.30,1.69) - ramp(1.69,1.89)
        let second = ramp(1.70,1.95) - ramp(1.95,2.40)
        let height = arc(0.65,1.86) + 0.42*arc(1.86,2.60)
        let bounce = sin(phase*2)
        let coil = swing + 0.55*tap
        let stretch = reach + 0.72*second
        let flick = ramp(0.08,0.21) - ramp(0.21,0.36)
        let listen = ramp(2.20,2.46) - ramp(2.50,2.76)
        let glance = ramp(2.17,2.42) - ramp(2.66,2.95)
        let tug = ramp(2.12,2.32) - ramp(2.32,2.55)
        let settle = ramp(2.35,2.56) - ramp(2.56,2.85)
        func move(_ x:CGFloat,_ y:CGFloat){ g.move(to:CGPoint(x:x,y:y)) }
        func line(_ x:CGFloat,_ y:CGFloat){ g.addLine(to:CGPoint(x:x,y:y)) }
        func curve(_ a:CGFloat,_ b:CGFloat,_ c:CGFloat,_ d:CGFloat,_ x:CGFloat,_ y:CGFloat) {
            g.addCurve(to:CGPoint(x:x,y:y),control1:CGPoint(x:a,y:b),control2:CGPoint(x:c,y:d))
        }
        func fill(_ color:CGColor) { g.closePath(); g.setFillColor(color); g.fillPath() }
        func stroke(_ width:CGFloat,_ color:CGColor) {
            g.setStrokeColor(color); g.setLineWidth(width); g.strokePath()
        }
        func pivot(_ x:CGFloat,_ y:CGFloat,_ angle:CGFloat){
            g.translateBy(x:x,y:y); g.rotate(by:angle); g.translateBy(x:-x,y:-y)
        }

        // The swat sends a glint down the cable. Use the very same path for
        // the moving dash so it follows both bends as the plug rocks.
        let lift = 34*tug - 9*settle
        move(710,953); curve(855,943,910,1062,695,1112)
        curve(538,1155,320,1164,342,1095)
        curve(363,1035,493,1066,602,1094)
        curve(839,1157,865,1048-lift,973,1065-lift)
        let cable = g.path!
        stroke(21,ink)
        if t > 0.72 && t < 2.30 {
            let distance = 1490 * (t-0.72) / 1.58
            g.saveGState()
            g.addPath(cable)
            g.setLineDash(phase: 64-distance, lengths: [64, 1800])
            stroke(9,paper)
            g.restoreGState()
        }
        g.saveGState()
        g.translateBy(x: 0, y: -lift)
        pivot(973,1065,-0.17*tug+0.08*settle)
        move(951,1069); curve(957,1030,976,1029,999,1031); line(1048,1034)
        curve(1077,1034,1066,1102,1032,1101); line(968,1095)
        curve(951,1094,944,1086,951,1069); fill(ink)
        move(1035,1079); curve(1034,1063,1046,1044,1059,1046); line(1096,1049)
        curve(1119,1050,1096,1093,1081,1090); line(1041,1088)
        curve(1038,1088,1034,1085,1035,1079)
        g.closePath(); g.setFillColor(paper); g.setStrokeColor(ink); g.setLineWidth(8); g.drawPath(using:.fillStroke)
        move(1054,1074); line(1082,1075); line(1091,1064); stroke(7,ink)
        let signal = ramp(2.16,2.31) - ramp(2.42,2.62)
        if signal > 0 {
            g.setAlpha(signal)
            move(1135,1043); line(1135+24*signal,1043-26*signal)
            move(1147,1074); line(1147+40*signal,1074)
            move(1135,1105); line(1135+24*signal,1105+26*signal)
            stroke(13,ink)
        }
        g.restoreGState()

        // The base of the tail is fixed. Its tip lags the two bends.
        let whip = ramp(0.43,0.86) - ramp(0.86,1.38)
        let tx=37*sin(phase-0.6)-53*whip, ty=28*sin(phase*2-0.3)-82*whip+62*listen
        let bend=20*sin(phase)-32*stretch
        move(350,1018); curve(247,1045,148+bend,954,186+bend,827)
        curve(218+bend,714+ty,157+tx,786+ty,114+tx,750+ty)
        curve(64+tx,705+ty,176+tx,608+ty,249+tx,675+ty)
        curve(324+tx,750+ty,253+bend,818,264+bend,893)
        curve(269+bend,934,299,956,344,965); fill(ink)

        // A single contour defines the back, three resting paws and two gaps.
        let breath=5*sin(phase) + 17*coil - 14*stretch
        move(448,647+breath); curve(351-breath,725+breath,270-breath,847,298,954)
        curve(308,1018,324,1035,388,1032); line(514,1032)
        curve(560,1030,538,937,524,901); curve(524,889,558,948,552,1006)
        curve(549,1037,580,1035,600,1033); curve(619,1030,615,1008,614,1000)
        curve(621,1003,624,1022,618,1031); curve(678,1042,675,989,645,973)
        curve(640,922,625,874,632,879); curve(646,903,651,943,656,969)
        curve(677,983,678,1014,671,1025); curve(728,1037,746,1005,731,965)
        curve(752+breath,894,749,798,707,698); line(680,617); fill(ink)

        // Shoulder, elbow and paw use distinct travel distances on each swat.
        let px = 842-46*swing+29*reach-30*tap+25*second
        let py = 531+95*swing-44*reach+62*tap-36*second+4*bounce
        move(661,637); curve(734,622+39*swing,px-69,py+16,px-36,py-22)
        curve(px-14,py-52,px+19,py-50,px+35,py-26)
        curve(px+55,py+3,px+35,py+35,px+3,py+45)
        curve(px-17,py+95,766+20*swing,728+30*swing,707,792)
        line(651,740); fill(ink)
        if stretch > 0 {
            g.saveGState()
            g.setAlpha(stretch)
            move(px-22,py-17); curve(px-23,py-11,px-22,py-6,px-18,py-1)
            move(px-6,py-23); curve(px-7,py-16,px-6,py-12,px-2,py-7)
            stroke(6,paper)
            g.restoreGState()
        }

        // Pivot the entire skull, then articulate eyes, pupils and whiskers in its space.
        g.saveGState()
        g.translateBy(x:6*reach-9*swing, y:breath-10*height+7*swing)
        pivot(566,618,0.06*coil-0.078*height+0.016*sin(phase)+0.17*glance)
        move(410,683); curve(357,632,371,577,382,547)
        let ear = flick + 0.6*listen
        curve(341-19*ear,402+33*ear,366-46*ear,351+36*ear,489,428)
        curve(498,422,510,415,529,407)
        curve(538+34*listen,289+16*listen,576+23*listen,264+10*listen,650,385)
        curve(779,420,796,551,713,624)
        curve(661,728,491,747,410,683); fill(ink)

        let blink = 1 - 0.96*(ramp(2.43,2.51)-ramp(2.54,2.65))
        func eye(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ h:CGFloat) {
            g.saveGState()
            g.translateBy(x:x,y:y); g.rotate(by:-0.32)
            let socket = CGRect(x:-width/2,y:-h*blink/2,width:width,height:h*blink)
            g.setFillColor(paper); g.fillEllipse(in:socket)
            g.addEllipse(in:socket); g.clip()
            g.setAlpha(min(1,blink*3))
            g.setFillColor(ink)
            g.fillEllipse(in:CGRect(x:5-6*height-8*glance,y:-32-9*height+9*coil+31*glance,width:29,height:42))
            g.restoreGState()
        }
        eye(579,519,78,95); eye(675,478,65,91)
        move(431,597-13*stretch); curve(457,581,478,578,508,577)
        move(448,633); curve(471,612,493,603,515,597)
        move(478-9*stretch,662+12*stretch); curve(491,640,503,630,524,615)
        move(725,499); curve(738,489,752,481,773,477)
        move(729,518); curve(749,513,754,512,776,512); stroke(7,paper)
        g.restoreGState()

        // Two ballistic arcs. The ink marks only flash on contact.
        g.saveGState()
        g.translateBy(x:24*height+6*sin(phase),y:-103*height+4*bounce)
        let flutter = arc(0.65,1.86) * sin((t-0.65)*2*CGFloat.pi/1.21)
        pivot(978,363,0.21*height+0.026*sin(phase*2)+0.13*flutter-0.09*settle)
        move(846,269); curve(912,240,988,216,1049,203)
        curve(1058,201,1061,204,1065,214); line(1139,443)
        curve(1142,452,1138,453,1131,456); line(921,525)
        curve(910,528,906,524,903,515)
        curve(867,429,850,366,836,285); curve(834,276,838,273,846,269)
        g.closePath(); g.setFillColor(paper); g.setStrokeColor(ink); g.setLineWidth(18); g.drawPath(using:.fillStroke)
        move(872,294); curve(926,273,985,253,1040,241); line(1085,390); line(912,444)
        g.closePath(); stroke(13,ink)
        move(900,405); line(941,346); curve(948,335,955,338,962,344)
        line(1002,373); line(1022,349); curve(1027,342,1034,344,1040,349)
        line(1080,369); line(1086,391); line(910,446); fill(ink)
        g.fillEllipse(in:CGRect(x:979,y:276,width:49,height:48))
        let flash = ramp(0.6,0.69)-ramp(0.77,0.96)+ramp(1.81,1.9)-ramp(1.97,2.14)
        if flash>0 {
            g.setAlpha(flash)
            move(850,200); line(850-34*flash,200-24*flash)
            move(884,180); line(884-17*flash,180-37*flash)
            stroke(19,ink)
        }
        g.restoreGState()
    }
}

#if !DESKTOP
extension USBCat {
    static func bitmap(size: Int, t: CGFloat, alpha: Bool) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:size*4,bitsPerPixel:32)!
        let area = CGRect(x:0,y:0,width:size,height:size)
        let g=NSGraphicsContext(bitmapImageRep:rep)!.cgContext
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current=NSGraphicsContext(cgContext:g,flipped:true)
        g.translateBy(x:0,y:CGFloat(size)); g.scaleBy(x:1,y:-1)
        if alpha { g.clear(area) } else { g.setFillColor(NSColor.white.cgColor); g.fill(area) }
        render(in:area,seconds:t)
        g.flush()
        return rep
    }

    // The same three poses serve as distinct sample photos in the gallery.
    static func samples() throws {
        let folder = URL(fileURLWithPath:"target/cat-frames")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for (index,t) in [0.0,0.43,1.16,0.69,2.52,1.92,3.0].enumerated() {
            let png = bitmap(size:640,t:t,alpha:false).representation(using:.png,properties:[:])!
            try png.write(to:folder.appendingPathComponent("\(index+1).png"))
        }
    }

    static func stream(alpha: Bool, fps: Int = 60, size: Int = 1080) {
        // The frame at exactly 3 s is identical to frame zero. Omit it to avoid a hold at the seam.
        for frame in 0..<Int(period)*fps {
            autoreleasepool {
                let b=bitmap(size:size,t:CGFloat(frame)/CGFloat(fps),alpha:alpha)
                FileHandle.standardOutput.write(Data(bytes:b.bitmapData!, count:b.bytesPerRow * b.pixelsHigh))
            }
        }
    }
}
#endif
