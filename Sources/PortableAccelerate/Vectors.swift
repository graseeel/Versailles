import Foundation

// Plain loops over pointers on purpose: they are quick enough in a debug build too, where the tests go through minutes of sound,
// and an optimized one turns them into vector instructions by itself. A result may go over one of its own inputs.

// MARK: - Number by number

public func vDSP_vclr(_ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length) {
    var i = 0
    while i < Int(n) { c[i &* ic] = 0; i &+= 1 }
}

public func vDSP_vfill(_ a: UnsafePointer<Float>, _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length) {
    let value = a.pointee
    var i = 0
    while i < Int(n) { c[i &* ic] = value; i &+= 1 }
}

public func vDSP_vadd(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    var i = 0
    while i < Int(n) { c[i &* ic] = a[i &* ia] + b[i &* ib]; i &+= 1 }
}

/// The second minus the first: the original asks for them in this order.
public func vDSP_vsub(
    _ b: UnsafePointer<Float>, _ ib: vDSP_Stride, _ a: UnsafePointer<Float>, _ ia: vDSP_Stride,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    var i = 0
    while i < Int(n) { c[i &* ic] = a[i &* ia] - b[i &* ib]; i &+= 1 }
}

public func vDSP_vmul(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    var i = 0
    while i < Int(n) { c[i &* ic] = a[i &* ia] * b[i &* ib]; i &+= 1 }
}

public func vDSP_vsadd(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    let more = b.pointee
    var i = 0
    while i < Int(n) { c[i &* ic] = a[i &* ia] + more; i &+= 1 }
}

public func vDSP_vsmul(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    let times = b.pointee
    var i = 0
    while i < Int(n) { c[i &* ic] = a[i &* ia] * times; i &+= 1 }
}

/// Two vectors, each with its own weight, added.
public func vDSP_vsmsma(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>,
    _ c: UnsafePointer<Float>, _ ic: vDSP_Stride, _ d: UnsafePointer<Float>,
    _ e: UnsafeMutablePointer<Float>, _ ie: vDSP_Stride, _ n: vDSP_Length
) {
    let first = b.pointee, second = d.pointee
    var i = 0
    while i < Int(n) { e[i &* ie] = a[i &* ia] * first + c[i &* ic] * second; i &+= 1 }
}

/// The product of the first two, plus the third.
public func vDSP_vma(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride,
    _ c: UnsafePointer<Float>, _ ic: vDSP_Stride, _ d: UnsafeMutablePointer<Float>, _ id: vDSP_Stride, _ n: vDSP_Length
) {
    var i = 0
    while i < Int(n) { d[i &* id] = a[i &* ia] * b[i &* ib] + c[i &* ic]; i &+= 1 }
}

/// What is under the threshold becomes zero, and so does what is not a number.
public func vDSP_vthres(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    let least = b.pointee
    var i = 0
    while i < Int(n) {
        let value = a[i &* ia]
        c[i &* ic] = value >= least ? value : 0
        i &+= 1
    }
}

public func vvlogf(_ y: UnsafeMutablePointer<Float>, _ x: UnsafePointer<Float>, _ n: UnsafePointer<Int32>) {
    var i = 0
    while i < Int(n.pointee) { y[i] = log(x[i]); i &+= 1 }
}

// MARK: - Complex

/// From pairs to two separate parts. The stride of the pairs counts single numbers, so 2 means one after the other.
public func vDSP_ctoz(
    _ c: UnsafePointer<DSPComplex>, _ ic: vDSP_Stride, _ z: UnsafePointer<DSPSplitComplex>, _ iz: vDSP_Stride, _ n: vDSP_Length
) {
    let real = z.pointee.realp, imaginary = z.pointee.imagp, step = ic / 2
    var i = 0
    while i < Int(n) {
        let pair = c[i &* step]
        real[i &* iz] = pair.real
        imaginary[i &* iz] = pair.imag
        i &+= 1
    }
}

public func vDSP_ztoc(
    _ z: UnsafePointer<DSPSplitComplex>, _ iz: vDSP_Stride, _ c: UnsafeMutablePointer<DSPComplex>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    let real = z.pointee.realp, imaginary = z.pointee.imagp, step = ic / 2
    var i = 0
    while i < Int(n) { c[i &* step] = DSPComplex(real: real[i &* iz], imag: imaginary[i &* iz]); i &+= 1 }
}

/// The square of the size of each one.
public func vDSP_zvmags(
    _ a: UnsafePointer<DSPSplitComplex>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
    let real = a.pointee.realp, imaginary = a.pointee.imagp
    var i = 0
    while i < Int(n) {
        let x = real[i &* ia], y = imaginary[i &* ia]
        c[i &* ic] = x * x + y * y
        i &+= 1
    }
}

/// The complex product of the first two, plus the third.
public func vDSP_zvma(
    _ a: UnsafePointer<DSPSplitComplex>, _ ia: vDSP_Stride, _ b: UnsafePointer<DSPSplitComplex>, _ ib: vDSP_Stride,
    _ c: UnsafePointer<DSPSplitComplex>, _ ic: vDSP_Stride, _ d: UnsafePointer<DSPSplitComplex>, _ id: vDSP_Stride, _ n: vDSP_Length
) {
    let first = a.pointee, second = b.pointee, more = c.pointee, result = d.pointee
    var i = 0
    while i < Int(n) {
        let x = first.realp[i &* ia], y = first.imagp[i &* ia], u = second.realp[i &* ib], v = second.imagp[i &* ib]
        let real = more.realp[i &* ic] + (x * u - y * v), imaginary = more.imagp[i &* ic] + (x * v + y * u)
        result.realp[i &* id] = real
        result.imagp[i &* id] = imaginary
        i &+= 1
    }
}

// MARK: - One number out of many

// Added in 64 bits: a long sum loses nothing on the way, so the answer is the exact one, rounded once.

private func total(_ a: UnsafePointer<Float>, _ ia: Int, _ n: vDSP_Length) -> Float {
    var i = 0, sum = 0.0
    while i < Int(n) { sum += Double(a[i &* ia]); i &+= 1 }
    return Float(sum)
}

private func product(_ a: UnsafePointer<Float>, _ ia: Int, _ b: UnsafePointer<Float>, _ ib: Int, _ n: vDSP_Length) -> Float {
    var i = 0, sum = 0.0
    while i < Int(n) { sum += Double(a[i &* ia]) * Double(b[i &* ib]); i &+= 1 }
    return Float(sum)
}

public func vDSP_sve(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    c.pointee = total(a, ia, n)
}

/// Of nothing at all, not a number. So are the two means below.
public func vDSP_meanv(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    c.pointee = total(a, ia, n) / Float(n)
}

public func vDSP_svesq(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    c.pointee = product(a, ia, a, ia, n)
}

public func vDSP_measqv(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    c.pointee = product(a, ia, a, ia, n) / Float(n)
}

public func vDSP_rmsqv(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    c.pointee = (product(a, ia, a, ia, n) / Float(n)).squareRoot()
}

public func vDSP_dotpr(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length
) {
    c.pointee = product(a, ia, b, ib, n)
}

/// The largest, or minus infinity when there is none. What is not a number never is: the original lets it through or not,
/// depending on where it falls.
public func vDSP_maxv(_ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ n: vDSP_Length) {
    c.pointee = largest(a, ia, n).value
}

/// The largest without its sign, and the first place it is in, counted in single numbers.
public func vDSP_maxmgvi(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ i: UnsafeMutablePointer<vDSP_Length>, _ n: vDSP_Length
) {
    var index = 0, best: Float = 0, place = 0
    while index < Int(n) {
        let size = abs(a[index &* ia])
        if size > best { (best, place) = (size, index) }
        index &+= 1
    }
    c.pointee = best
    i.pointee = vDSP_Length(place &* ia)
}

func largest(_ a: UnsafePointer<Float>, _ ia: Int, _ n: vDSP_Length) -> (place: Int, value: Float) {
    var i = 0, best = -Float.infinity, place = 0
    while i < Int(n) {
        let value = a[i &* ia]
        if value > best { (best, place) = (value, i) }
        i &+= 1
    }
    return (place, best)
}

// MARK: - Tables

/// Adds a line, times a number, to another one.
private func add(_ line: UnsafePointer<Float>, _ step: Int, times: Float, to sum: UnsafeMutablePointer<Float>, _ sumStep: Int, _ n: Int) {
    var i = 0
    while i < n { sum[i &* sumStep] += line[i &* step] * times; i &+= 1 }
}

/// The product of a table of `m` lines of `p` and one of `p` lines of `n`.
public func vDSP_mmul(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ m: vDSP_Length, _ n: vDSP_Length, _ p: vDSP_Length
) {
    vDSP_vclr(c, ic, m &* n)
    let wide = Int(n), middle = Int(p)
    var row = 0
    while row < Int(m) {
        var i = 0
        while i < middle {
            add(b + i &* wide &* ib, ib, times: a[(row &* middle &+ i) &* ia], to: c + row &* wide &* ic, ic, wide)
            i &+= 1
        }
        row &+= 1
    }
}

/// The filter laid over the signal, one place further for each result.
public func vDSP_conv(
    _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ f: UnsafePointer<Float>, _ iff: vDSP_Stride,
    _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length, _ p: vDSP_Length
) {
    vDSP_vclr(c, ic, n)
    var i = 0
    while i < Int(p) {
        add(a + i &* ia, ia, times: f[i &* iff], to: c, ic, Int(n))
        i &+= 1
    }
}
