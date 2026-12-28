package androidx.graphics.path

import android.graphics.Path
import android.graphics.PointF

/**
 * 仿真台专用桩（只进测试）：原 PathIteratorImpl 静态块加载
 * Android bionic .so，Robolectric JVM 上必 UnsatisfiedLinkError，
 * Glasmio 玻璃凸度首帧就调 Path.iterator 导致截图全灭。
 * 本桩去掉 native 加载，Api34 子类走框架 PathIterator。
 */
abstract class PathIteratorImpl(
    val path: Path,
    val conicEvaluation: PathIterator.ConicEvaluation,
    val tolerance: Float
) {
    abstract fun calculateSize(includeConvertedConics: Boolean): Int
    abstract fun hasNext(): Boolean
    abstract fun peek(): PathSegment.Type
    abstract fun next(points: FloatArray, offset: Int = 0): PathSegment.Type

    fun next(): PathSegment {
        val pts = FloatArray(8)
        val type = next(pts, 0)
        val count = when (type) {
            PathSegment.Type.Move, PathSegment.Type.Line -> 1
            PathSegment.Type.Quadratic, PathSegment.Type.Conic -> 2
            PathSegment.Type.Cubic -> 3
            else -> 0
        }
        // PathSegment 构造器 internal，测试桩反射构造
        val ctor = PathSegment::class.java.getDeclaredConstructor(
            PathSegment.Type::class.java, Array<PointF>::class.java,
            Float::class.javaPrimitiveType
        )
        ctor.isAccessible = true
        return ctor.newInstance(
            type,
            Array(count) { PointF(pts[it * 2], pts[it * 2 + 1]) },
            0f
        ) as PathSegment
    }
}
