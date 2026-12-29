import AppKit

// One six-second, 960 x 416 sequence per README heading. The two languages
// share the timing, on-screen cues and geometry of the same application views.
enum Chapter: String { case start, mirror, photos, files, faq, credits }

extension Promo {
    private static let gallery = ["05-gallery","06-selected"].map(workspace)
    private static let documents = ["07-files","08-uploaded","08-selected","09-downloaded"].map(workspace)
    private static let duplicate = workspace("10-duplicate")
    private static let mirroring = workspace("mirror")
    private static let ready = mirror("410-ready")
    private static let typed = mirror("410-typing")
    private static let about = mirror("410-about")
    private static let menu = mirror("410-menu")

    static func chapter(_ section:Chapter) {
        for frame in 0..<60 {
            autoreleasepool {
                let b=chapterFrame(section,CGFloat(frame)/10)
                FileHandle.standardOutput.write(Data(bytes:b.bitmapData!,count:b.bytesPerRow * b.pixelsHigh))
            }
        }
    }

    private static func chapterFrame(_ section:Chapter, _ t:CGFloat) -> NSBitmapImageRep {
        let b=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:960,pixelsHigh:416,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:960*4,bitsPerPixel:32)!
        let context=NSGraphicsContext(bitmapImageRep:b)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current=NSGraphicsContext(cgContext:context.cgContext,flipped:true)
        context.cgContext.translateBy(x:0,y:416)
        context.cgContext.scaleBy(x:1,y:-1)
        NSGraphicsContext.current?.imageInterpolation = .high
        paper.setFill()
        NSRect(x:0,y:0,width:960,height:416).fill()
        let scene = min(2,Int(t/2))
        let u = t - CGFloat(scene*2)

        // Editorial annotation only. Nothing is sent to a desktop or device.
        func cue(_ x:CGFloat,_ y:CGFloat,_ begin:CGFloat, color:NSColor = ink) {
            let p=step(t,begin,0.62)
            if p <= 0 || p >= 1 { return }
            let radius=9+22*p
            let dot=NSBezierPath(ovalIn:CGRect(x:x-5,y:y-5,width:10,height:10))
            color.withAlphaComponent(0.72*(1-p)).setFill(); dot.fill()
            let ring=NSBezierPath(ovalIn:CGRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius))
            ring.lineWidth=2.5
            color.withAlphaComponent(0.7*(1-p)).setStroke(); ring.stroke()
        }

        func title(_ label:String,_ lines:[(String,String)], _ caption:String) {
            logo.draw(in:CGRect(x:33,y:30,width:40,height:40),from:.zero,operation:.sourceOver,
                      fraction:1,respectFlipped:true,hints:nil)
            write(label,x:84,y:40,size:17,weight:.semibold,color:muted)
            let line=lines[scene]
            for (i,text) in [line.0,line.1].enumerated() {
                // Keep individual strings inside the photo-free caption column.
                var font:CGFloat = english ? 33 : 36
                while (text as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:font,weight:.bold)]).width > 267 {
                    font -= 0.5
                }
                write(text,x:34,y:138+CGFloat(i)*45+(1-step(u,0,0.26))*4,size:font,weight:.bold,tracking:-0.8)
            }
            write(caption,x:36,y:257,size:17,weight:.medium,color:muted)
            for i in 0..<3 {
                let track=NSRect(x:36+CGFloat(i)*49,y:343,width:42,height:4)
                let base=NSBezierPath(roundedRect:track,xRadius:2,yRadius:2)
                ink.withAlphaComponent(0.15).setFill(); base.fill()
                if i<=scene {
                    let fraction:CGFloat = i==scene ? 0.1+0.9*u/2 : 1
                    let bar=NSBezierPath(roundedRect:CGRect(x:track.minX,y:343,width:42*fraction,height:4),xRadius:2,yRadius:2)
                    ink.setFill(); bar.fill()
                }
            }
            write(localized("示例数据","Sample data"),x:36,y:363,size:13,weight:.medium,color:muted)
        }
        switch section {
        case .start:
            title(localized("第一次用","Getting started"),
                  english ? [("Connect","over USB."),("Unlock","your phone."),("Your screen","is live.")] :
                            [("连接手机","插上数据线"),("解锁手机","允许调试"),("连接成功","自动投屏")],
                  ["USB",localized("首次连接","Allow USB debugging"),localized("手机画面已显示","Mirroring on Mac")][scene])
            detail(scene == 2 ? mirroring : desktop[scene],CGRect(x:218,y:scene == 0 ? 268 : 0,width:832,height:260),
                   x:321,y:120,width:600)
            if t>=2 {
                let x=715+260*(1-step(t,2,0.5))
                display(t<4 ? connecting : phone,x:x,y:32,width:201,time:t)
            }
        case .mirror:
            title(localized("投屏反控","Screen mirroring"),
                  english ? [("Click the","text field."),("Type on","your Mac."),("Turn the","phone sideways.")] :
                            [("点一下","手机输入框"),("用 Mac 键盘","输入文字"),("转到横屏","打开更多")],
                  [localized("鼠标点选","Click to focus"),localized("周六见！","See you Saturday!"),localized("工具栏随画面旋转","Controls stay in reach")][scene])
            if scene<2 {
                let screen=scene==0 ? ready : typed
                display(screen,x:532,y:20,width:216,time:t)
                let pull=step(t,0.22,0.32)-step(t,3.52,0.38)
                if pull>0 {
                    detail(screen,CGRect(x:42,y:566,width:326,height:49),x:376,y:282+145*(1-pull),width:513,
                           canvas:CGSize(width:410,height:660),radius:14)
                    cue(486,324,1.49)
                }
            } else {
                display(wide,x:359,y:18,width:545,time:t)
                let opacity=step(t,4.62,0.18)
                controls.draw(in:CGRect(x:676,y:88,width:164,height:164*controls.size.height/controls.size.width),
                              from:.zero,operation:.sourceOver,fraction:opacity,respectFlipped:true,hints:nil)
                cue(887,300,4.19,color:.white)
            }
        case .photos:
            title(localized("手机图库","Phone gallery"),
                  english ? [("Choose","a photo."),("Save the","original."),("Or import into","Apple Photos.")] :
                            [("打开图库","挑一张照片"),("选好原图","保存到 Mac"),("也能自动","导入「照片」")],
                  ["⌘ 2",localized("导出所选项目","Export selection"),localized("已开启自动导入","Auto-import enabled")][scene])
            detail(scene == 2 ? desktop[3] : gallery[scene], galleryArea,
                   x:320,y:100,width:606)
            if scene == 2 { importResult(desktop[3]) }
            cue(404,220,1.52)
            cue(english ? 862 : 875,124,3.2,color:.white)
        case .files:
            title(localized("手机文件","Phone files"),
                  english ? [("Send a PDF","to your phone."),("Select","the PDF."),("Save it back","to your Mac.")] :
                            [("把文稿","发到手机"),("在手机文件里","选中文稿"),("保存一份","到 Mac")],
                  [localized("发到手机","Send to phone"),"Trip.pdf",localized("存到 Mac","Save to Mac")][scene])
            let state=t<1.5 ? 0 : t<2.8 ? 1 : t<4.5 ? 2 : 3
            detail(documents[state],CGRect(x:220,y:0,width:832,height:280),x:312,y:70,width:620)
            if state != 0 {
                let y=302+(1-step(t,state==3 ? 4.5 : 1.5,0.32))*20
                detail(documents[state==3 ? 3 : 1],CGRect(x:220,y:680,width:832,height:36),x:312,y:y,width:620,radius:9)
            }
            cue(english ? 864 : 878,95,1.02,color:.white)
            cue(376,200,2.34)
            cue(english ? 762 : 793,95,4.0,color:.white)
        case .faq:
            title(localized("重复导入？","Duplicates?"),
                  english ? [("Four new","originals."),("Reconnect","the phone."),("Same files,","no duplicates.")] :
                            [("首次导入","新增 4 项"),("再次连接","检查图库"),("没有重复","新增 0 项")],
                  [localized("3 张照片和 1 个视频","3 photos and 1 video"),localized("同一台手机","Same phone"),localized("已有 4 项","4 already in Photos")][scene])
            let source=[desktop[3],desktop[1],duplicate][scene]
            detail(source,galleryArea,x:312,y:96+(1-step(u,0,0.32))*14,width:620)
            if scene != 1 { importResult(source) }
        case .credits:
            title(localized("开源致谢","Open source"),
                  english ? [("Open the","More menu."),("Choose","About."),("Thank you,","taxiao213.")] :
                            [("打开投屏","点「更多」"),("选择","关于应用"),("感谢他晓","开源分享")],
                  ["ScreenMoor",localized("关于 ScreenMoor","About ScreenMoor"),"taxiao213 / uniscrcpy"][scene])
            display(scene==2 ? about : phone,x:514,y:21,width:216,time:t)
            cue(709,50,1.47,color:.white)
            if scene==1 {
                menu.draw(in:CGRect(x:640,y:68,width:184,height:184*menu.size.height/menu.size.width),
                          from:.zero,operation:.sourceOver,fraction:step(u,0,0.22),respectFlipped:true,hints:nil)
                cue(702,328,3.45,color:.white)
            } else if scene==2 {
                detail(about,CGRect(x:38,y:603,width:334,height:21),x:354,y:322+(1-step(u,0,0.3))*72,width:540,
                       canvas:CGSize(width:410,height:660),radius:12)
            }
        }
        context.flushGraphics()
        return b
    }

    private static func importResult(_ workspace: NSImage) {
        detail(workspace, CGRect(x:222,y:662,width:829,height:54), x:312,y:323,width:620,radius:10)
    }
}
