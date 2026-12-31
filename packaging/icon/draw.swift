// Bloom • all dimensions are in 1024-unit artwork coordinates, y points down.
// The generated blossom plate is seen through the diaphragm and front element.
import Accelerate
import Foundation
import ImageIO
import CoreGraphics

typealias RGB = SIMD3<Double>
typealias Pixel = SIMD4<Double>
let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
let rgba = CGImageAlphaInfo.premultipliedLast.rawValue
let tau = Double.pi * 2
func sat(_ v: Double) -> Double { min(1, max(0, v)) }
func sq(_ x: Double) -> Double { x*x }
func bell(_ x: Double, _ w: Double) -> Double { exp(-sq(x/w)) }
func fade(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let f = sat((x-a)/(b-a))
    return f*f*(3-2*f)
}
func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a+(b-a)*t }
func metal(_ v: Double) -> RGB { RGB(v*0.985,v*0.989,v*1.025) }
func opaque(_ c: RGB) -> Pixel { Pixel(c,1) }
func over(_ a: Pixel, _ b: Pixel) -> Pixel { a + b*(1-a.w) }
func noise(_ x: Int, _ y: Int) -> Double {
    var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263)
    h = (h ^ (h >> 13)) &* 1274126177
    return Double(h ^ (h >> 16)) / 4294967296 - 0.5
}
func write(_ image: CGImage, _ path: String) {
    let file = URL(fileURLWithPath:path) as CFURL
    let out = CGImageDestinationCreateWithURL(file, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(out,image,nil)
    precondition(CGImageDestinationFinalize(out))
}

struct Plate {
    let bitmap: CGContext
    let pixels: UnsafePointer<UInt8>
    let side: Int
    init(_ path: String) {
        let src = CGImageSourceCreateWithURL(URL(fileURLWithPath:path) as CFURL,nil)!
        let image = CGImageSourceCreateImageAtIndex(src,0,nil)!
        precondition(image.width == image.height)
        side = image.width
        bitmap = CGContext(data:nil,width:side,height:side,bitsPerComponent:8,
                           bytesPerRow:4*side,space:p3,bitmapInfo:rgba)!
        bitmap.draw(image,in:CGRect(x:0,y:0,width:side,height:side))
        pixels = UnsafePointer(bitmap.data!.assumingMemoryBound(to:UInt8.self))
    }
    init(blurring plate: Plate, width: UInt32) {
        side = plate.side
        bitmap = CGContext(data:nil,width:side,height:side,bitsPerComponent:8,
                           bytesPerRow:4*side,space:p3,bitmapInfo:rgba)!
        pixels = UnsafePointer(bitmap.data!.assumingMemoryBound(to:UInt8.self))
        var src = vImage_Buffer(data:plate.bitmap.data!,height:UInt(side),width:UInt(side),rowBytes:4*side)
        var dst = vImage_Buffer(data:bitmap.data!,height:UInt(side),width:UInt(side),rowBytes:4*side)
        let flags = vImage_Flags(kvImageEdgeExtend)
        precondition(vImageTentConvolve_ARGB8888(&src,&dst,nil,0,0,width,width,nil,flags) == kvImageNoError)
    }
    func sample(_ u: Double, _ v: Double) -> RGB {
        let x = sat(u)*Double(side-1), y = sat(v)*Double(side-1)
        let ix = min(Int(x),side-2), iy = min(Int(y),side-2)
        let dx = x-Double(ix), dy = y-Double(iy)
        func read(_ i: Int) -> RGB {
            RGB(Double(pixels[i]),Double(pixels[i+1]),Double(pixels[i+2]))
        }
        let i = (iy*side+ix)*4, j = i+side*4
        return mix(mix(read(i),read(i+4),dx),mix(read(j),read(j+4),dx),dy)
    }
}
let plate = Plate(CommandLine.arguments.dropFirst().first ?? "sakura.png")
let softPlate = Plate(blurring:plate,width:15)
let rose = RGB(1,0.34,0.54)
let ice = RGB(0.58,0.79,1)
let violet = RGB(0.44,0.32,1)

// Rounded rectangular film perforations, with a recessed wall and burnished lip.
func film(_ x: Double, _ y: Double) -> Pixel {
    let u = x - 158*min(2,max(-2,(x/158).rounded()))
    let v = y - (y < 0 ? -440.0 : 440.0)
    let a = abs(u)-26, b = abs(v)-13
    let d = sqrt(sq(max(a,0))+sq(max(b,0)))+min(0,max(a,b))-18
    if d > 8 { return .zero }
    let nx = copysign(max(a,0),u), ny = copysign(max(b,0),v)
    let light = sat(0.48 + 0.5*(0.55*nx+0.835*ny)/max(1,d+18))
    if d < -4 { return opaque(metal(4+1.5*bell(v-19,9))) }
    if d < 0 { return opaque(metal(4+fade(-4,0,d)*(4+22*light))) }
    let color = metal(12+light*62+bell(d-1.2,0.77)*(8+light*60))
    let alpha = fade(3.9,1.6,d)
    return over(opaque(color)*alpha,Pixel(0,0,0,0.35*bell(d,4)))
}

// A shallow knurl behind the wide, bead-blasted retaining ring. The inner
// bevel and the sloped light trap see the opposite side of the studio.
func barrel(_ r: Double, _ t: Double, _ l: Double, _ grain: Double) -> RGB {
    let up = max(l,0), down = max(-l,0)
    let key = pow(up,7), bounce = pow(down,10)
    if r > 385 {
        let glint = bell(r-387.3,1.3)
        return metal(5 + (13+key*137+32*bounce)*glint + up*13)
    }
    if r > 366 {
        let a = t*174
        let flank = fade(-0.7,0.75,sin(a+0.9*sin(t+0.75)))
        let end = fade(366,370,r)*fade(386,383,r)
        let v = (5+13*up+4*down + (17+49*key+16*bounce)*flank + (15+44*key)*bell(sin(a+0.9*sin(t+0.75)-0.6),0.42)*flank)*end
        return metal(5+v+grain*2)
    }
    if r > 361.5 {
        return metal(8 + fade(366,363,r)*(36+55*up+12*down)
                     + (20+132*key+32*bounce)*bell(r-362.8,1.15))
    }
    if r > 317 {
        let broad = 63 + 20*l + 14*key + 7*bounce
        return metal(broad + grain*5 + 3*bell(r-360,3) - 4*bell(r-320,6))
    }
    if r > 313.5 {
        return metal(8 + fade(313.5,317,r)*27 + (18+145*bounce+26*key)*bell(r-316,1.05))
    }
    // Grazing light on the bright side. Low diffuse fill keeps the pitch
    // legible in shadow without putting a grey veil over the black troughs.
    let depth = (r-glassRadius)/(313.5-glassRadius)
    let envelope = fade(0,0.21,depth)*fade(1,0.88,depth)
    let phase = tau*(depth*14 + 1.5*sq(depth))
    let ridge = 0.5+0.5*sin(phase)
    let grazing = pow(max(0,cos(t-1.04)),3.1)
    let fill = 1-pow(up,6)
    let floor = 2+2*depth + (10*fill+7*down+59*grazing)*envelope
    let ribs = (10+18*fill+8*down+70*grazing)*(sq(ridge)-0.36)*envelope
    let spill = rose*((2+14*pow(max(0,cos(t-2.22)),5))*bell(depth-0.28,0.23)*(0.55+ridge))
    return metal(floor+ribs+grain*1.5)+spill
}

let glassScale = 1.09
let glassRadius = 247*glassScale
let aperture = 168.0

// Two distant blooms with soft lobes, masked behind the in-focus petals.
func distantFlower(_ c: RGB, _ x: Double, _ y: Double, _ size: Double, _ phase: Double) -> RGB {
    let dx = x/size, dy = y/size
    let radius = sqrt(dx*dx+dy*dy)
    if radius > 1.9 { return c }
    let a = atan2(dy,dx)+phase
    let lobe = 0.79+0.18*cos(5*a)
    let soft = fade(lobe+0.42,lobe-0.32,radius)
    let shadow = fade(221,111,c.x)
    let tint = mix(RGB(184,84,119),RGB(255,230,238),fade(0.04,0.64,radius))
    return mix(c,tint,0.80*soft*shadow)
}

func scene(_ x: Double, _ y: Double, _ r: Double, _ edge: Double) -> RGB {
    let s = r/aperture
    let mag = (0.94+0.14*sq(s))/356
    let u = 0.494+(0.985*x-0.174*y)*mag, v = 0.449+(0.174*x+0.985*y)*mag
    let focus = sqrt(sq(x+4)+sq(y-18))
    let blur = fade(66,156,focus)
    let soft = softPlate.sample(u,v)
    var c = mix(plate.sample(u,v),soft,blur)
    // Compress the magenta component in the translucent petal tissue.
    // Protect the ochre anthers and preserve the striations in the petals.
    let pink = fade(88,164,c.x)*fade(-25,17,c.z-c.y)
    let distance = fade(11,97,focus)
    let pearl = 0.62*c.x+0.38*c.y
    let white = RGB(106+0.68*pearl,80+0.70*pearl,88+0.70*pearl)
    let vein = c.y-soft.y
    c = mix(c,white,pink*(0.17+0.68*distance))
    c += RGB(0.42,0.56,0.52)*(pink*distance*vein*(1-0.80*blur))
    c += rose*(10*bell(x+71,100)*bell(y+72,90))
    c = distantFlower(c,x+128,y-58,29,0.11)
    c = distantFlower(c,x-69,y+106,29,-0.16)
    let vignette: Double = 1.045 - 0.045*sq(s) - 0.16*pow(s,6)
    let contact = (1-0.35*bell(edge,26))*(1-0.52*bell(edge,5))
    return c * (vignette*contact)
}

// At each radius a tangent to the aperture meets the blade above it at
// angle acos(aperture/r). Continuing the tangent gives a real lap joint.
func diaphragm(_ x: Double, _ y: Double, _ r: Double, _ t: Double, _ grain: Double) -> RGB {
    let step = tau/9, theta = t+0.23
    let delta = acos(min(1,aperture/r))
    let blade = floor((theta-delta)/step)*step
    let angle = theta-blade
    let seam = aperture-r*cos(angle)
    let inner = r*cos(angle-step)-aperture
    let hole = max(-seam,inner)
    if hole < 0 { return scene(x,y,r,-hole) }
    let side = 0.5 + 0.5*cos(blade+step+2.02)
    let zone = fade(244,168,r)
    let body = (12+51*zone+side*32)*(0.48+side*0.52)
    let shadow = (1-0.91*exp(-seam/12))*(1-0.48*exp(-inner/19))
    let edge = (14+side*29)*bell(seam-3,0.78) + (8+side*22)*bell(inner-2.7,0.8)
    let tint = (34*exp(-inner/16)+41*bell(inner-2.7,1.2))*fade(216,169,r)
    var color = metal(body*shadow+edge+grain*2.8)+rose*tint
    color *= fade(244,211,r)*(0.04+0.96*fade(1.0,2.7,seam))
    return color+RGB(3,3,6)
}

// Reflected studio light on the front element. The specular edge is common
// to the pupil and the leaves, but transmission dominates over the flower.
func glass(_ x: Double, _ y: Double, _ r: Double, _ t: Double, _ grain: Double) -> RGB {
    var c = diaphragm(x,y,r,t,grain)
    let rim = 247-r
    let west = max(0,cos(t+2.25)), east = max(0,cos(t-0.92))
    let bottom = y+123-0.00094*sq(x+9)-0.037*x
    let mask = fade(0.85,-0.85,bottom)*fade(9,16,rim)
    let spot = bell(x+57,190)*bell(y+187,116)
    let highlight = mask*(0.49+0.5*spot)*fade(242,222,r)
    let sheen = mix(RGB(102,193,238), RGB(249,253,255),sat(spot*1.14))
    c *= 1-0.27*bell(bottom-1.6,2.1)*fade(10,22,rim)
    c = mix(c,sheen,highlight)
    let low = bell(0.79*x+0.615*y-193,39)*bell(-0.615*x+0.79*y,83)
    c += (255-c)*ice*(low*0.65*fade(7,45,rim))
    c += rose*(23*bell(x+98,113)*bell(y-146,65))
    let g = sqrt(sq(x+18)+sq(y-4))
    for a in [153.0,162.0,176.0,194.0] {
        c += mix(ice,rose,west)*(bell(g-a,1.02)*(3+8*sq(west)+11*east))
    }
    let film = mix(violet,ice,pow(west,3)+pow(east,3))
    c *= fade(1,17,rim)
    c += violet*(39*bell(rim-15,6)*pow(max(0,cos(t+0.64)),16))
    c += ice*(39*bell(rim-14,3)*pow(west,10))
    c += film*((13+115*sq(west)+118*sq(east))*bell(rim-9,2.5))
    c += rose*(66*pow(max(0,cos(t-2.06)),9)*bell(rim-11,4))
    c += metal((7+104*pow(east,10)+51*pow(west,10))*bell(rim-2,0.85))
    return c
}

func lens(_ x: Double, _ y: Double, _ grain: Double) -> Pixel {
    let r = sqrt(x*x+y*y)
    if r > 389 {
        let d = sqrt(sq(x-6)+sq(y-12))-389
        let a = 0.58*bell(max(0,d),22)+0.30*bell(r-389,6)
        return Pixel(0,0,0,a)
    }
    let t = atan2(y,x)
    if r > glassRadius { return opaque(barrel(r,t,cos(t+2.26),grain)) }
    return opaque(glass(x/glassScale,y/glassScale,r/glassScale,t,grain))
}

// Continuous corners, rim and fill for the flattened macOS representation.
func frame(_ x: Double, _ y: Double) -> Pixel {
    let a = max(0,abs(x)-244), b = max(0,abs(y)-244)
    let d = 268 - pow(pow(a,2.34)+pow(b,2.34),1/2.34)
    if d < 0 { return .zero }
    let l = (-0.61*copysign(a,x)-0.79*copysign(b,y))/270
    let bright = max(0,l)
    let v = 52 - 22*y/512 + (19+99*bright)*bell(d-2.8,6.8) - 14*bell(d,1.6)
    return opaque(RGB(v,v,v+2))
}

enum Layer { case film, lens, flat }
func render(_ layer: Layer) -> CGImage {
    let context = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:4096,space:p3,bitmapInfo:rgba)!
    let bytes = context.data!.assumingMemoryBound(to:UInt8.self)
    DispatchQueue.concurrentPerform(iterations:1024) { row in
        let y = Double(row)-512
        if layer == .film && abs(y)<394 { return }
        for col in 0..<1024 {
            let x = Double(col)-512
            let grain = noise(col,row)
            var sum = Pixel.zero
            for j in 0..<4 {
                for i in 0..<4 {
                    let u = x+(Double(i)+0.5)/4, v = y+(Double(j)+0.5)/4
                    switch layer {
                    case .film: sum += film(u,v)
                    case .lens: sum += lens(u,v,grain)
                    case .flat:
                        let p = u/0.8046875, q = v/0.8046875
                        sum += over(lens(p,q,grain),over(film(p,q),frame(p,q)))
                    }
                }
            }
            let k = 4*(row*1024+col)
            let a = sum.w/16
            let dither = (noise(col+17,row+37)+noise(row+63,col))*a
            for i in 0..<3 {
                bytes[k+i] = UInt8(max(0,min(255*a,sum[i]/16+dither))+0.5)
            }
            bytes[k+3] = UInt8(a*255+0.5)
        }
    }
    return context.makeImage()!
}

// Optical-size adjustment for the ICNS thumbnails. Broaden the five petal
// tips and cut deeper valleys between them at subpixel scale. The original
// image supplies the tone, veins and reflected light under this hint.
func thumbnail(_ c: RGB, _ x: Double, _ y: Double, _ size: Int) -> RGB {
    let r = sqrt(x*x+y*y)
    if size > 64 || r > 0.165 { return c }
    // The even 16 px grid splits the heart across four pixels. Accentuate
    // the side lobes and separate the lower two tips without shifting the centre.
    if size == 16 {
        let dx = abs(x)*16, dy = y*16
        if dx == 0.5 && dy == -1.5 { return mix(c,RGB(255,198,226),0.90) }
        if dx == 1.5 && dy == -0.5 { return mix(c,RGB(255,178,205),0.95) }
        if dx == 0.5 && dy == -0.5 { return mix(c,RGB(192,48,89),0.77) }
        if dx == 0.5 && dy == 0.5 { return mix(c,RGB(252,137,185),0.76) }
        if dx == 1.5 && dy == 0.5 { return c*0.40 }
        if dx == 1.5 && dy == 1.5 { return mix(c,RGB(255,181,207),0.76) }
        if dx == 0.5 && dy == 1.5 { return c*0.55 }
        return c
    }
    let scale = Double(size)
    let strength = fade(76,16,scale)
    let tint = mix(RGB(164,35,70),RGB(255,199,221),fade(0.014,0.074,r))
    var coverage = 0.0
    for j in 0..<8 {
        for i in 0..<8 {
            let dx = x + ((Double(i)+0.5)/8-0.5)/scale
            let dy = y + ((Double(j)+0.5)/8-0.5)/scale
            let theta = atan2(dx,-dy)+0.105
            let nearest = theta-(theta*5/tau).rounded()*(tau/5)
            let radius = sqrt(dx*dx+dy*dy)
            let radial = (radius*cos(nearest)-0.072)/0.068
            let lateral = radius*sin(nearest)/0.044
            if sq(radial)+sq(lateral)<1 || radius<0.035 { coverage += 1.0/64 }
        }
    }
    let surround = c*(0.22+0.78*fade(0.124,0.16,r))
    let hinted = mix(surround,tint,fade(0.11,0.84,coverage))
    return mix(c,hinted,0.88*strength)
}

// Provide every point size explicitly. The standalone ICNS compiler may crop
// a large image to fill missing slots. Use a low-pass filter before decimation.
func catalog(_ directory: String) throws {
    let flat = render(.flat)
    let data = flat.dataProvider!.data!
    var images = [[String:String]]()
    for points in [16,32,128,256,512] {
        for scale in [1,2] {
            let size = points*scale
            let name = "Bloom-\(points)@\(scale)x.png"
            images.append(["idiom":"mac","size":"\(points)x\(points)","scale":"\(scale)x","filename":name])
            let path = directory+"/"+name
            if size == 1024 {
                write(flat,path)
                continue
            }
            let ctx = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,
                                bytesPerRow:size*4,space:p3,bitmapInfo:rgba)!
            // The high quality filter suppresses aliases on the funnel ribs.
            // Use box integration only on the outer film edge where negative
            // filter lobes would leave a faint halo in the alpha channel.
            var source = vImage_Buffer(data:UnsafeMutableRawPointer(mutating:CFDataGetBytePtr(data)),
                                       height:1024,width:1024,rowBytes:flat.bytesPerRow)
            var target = vImage_Buffer(data:ctx.data!,height:UInt(size),width:UInt(size),rowBytes:size*4)
            let status = vImageScale_ARGB8888(&source,&target,nil,vImage_Flags(kvImageHighQualityResampling))
            precondition(status == kvImageNoError)
            let bytes = ctx.data!.assumingMemoryBound(to:UInt8.self)
            let input = CFDataGetBytePtr(data)!
            let step = 1024/size
            let boost = fade(128,16,Double(size))
            for y in 0..<size {
                for x in 0..<size {
                    let k = 4*(size*y+x)
                    let dx = (Double(x)+0.5)/Double(size)-0.5
                    let dy = (Double(y)+0.5)/Double(size)-0.5
                    let r = sqrt(dx*dx+dy*dy)
                    let gain = 1 + boost*(0.1 + 0.57*bell(r-0.266,0.037))
                    var pixel = Pixel(Double(bytes[k]),Double(bytes[k+1]),Double(bytes[k+2]),Double(bytes[k+3]))
                    if max(abs(dx),abs(dy)) > 0.34 {
                        var sum = Pixel.zero
                        for row in y*step..<(y+1)*step {
                            let line = input+flat.bytesPerRow*row
                            for col in x*step..<(x+1)*step {
                                let i = 4*col
                                sum += Pixel(Double(line[i]),Double(line[i+1]),Double(line[i+2]),Double(line[i+3]))
                            }
                        }
                        pixel = sum/Double(step*step)
                    }
                    let color = thumbnail(RGB(pixel.x,pixel.y,pixel.z)*gain,dx,dy,size)
                    for channel in 0..<3 {
                        bytes[k+channel] = UInt8(min(pixel.w,color[channel])+0.5)
                    }
                    bytes[k+3] = UInt8(pixel.w+0.5)
                }
            }
            write(ctx.makeImage()!,path)
        }
    }
    let manifest: [String:Any] = ["info":["author":"xcode","version":1],"images":images]
    try JSONSerialization.data(withJSONObject:manifest).write(to:URL(fileURLWithPath:directory+"/Contents.json"))
}

if CommandLine.arguments.count > 2 {
    try catalog(CommandLine.arguments[2])
} else {
    write(render(.film),"AppIcon.icon/Assets/film.png")
    write(render(.lens),"AppIcon.icon/Assets/lens.png")
}
