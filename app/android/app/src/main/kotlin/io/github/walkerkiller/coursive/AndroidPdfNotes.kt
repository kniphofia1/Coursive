package io.github.walkerkiller.coursive

import android.content.Context
import android.graphics.Bitmap
import android.system.Os
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSFloat
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.state.PDExtendedGraphicsState
import com.tom_roush.pdfbox.pdmodel.graphics.blend.BlendMode
import com.tom_roush.pdfbox.pdmodel.graphics.color.PDColor
import com.tom_roush.pdfbox.pdmodel.graphics.color.PDDeviceRGB
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationMarkup
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceDictionary
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceStream
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDBorderStyleDictionary
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import com.tom_roush.pdfbox.rendering.PDFRenderer
import io.flutter.plugin.common.MethodCall
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import kotlin.math.max

/** Mirrors the working-copy metadata and displayed-page coordinates of the desktop editor. */
internal object AndroidPdfNotes {
    private const val ORIGIN = "CoursiveSourceSHA256"
    private const val MARGIN = "CoursiveRightMargin"
    private val saveLock = Any()

    // Long image decks must not keep a full compressed-file scratch buffer
    // per operation in the managed heap; PDFBox spills the excess to cache.
    private fun load(context: Context, file: File): PDDocument = PDDocument.load(
        file, MemoryUsageSetting.setupMixed(4L * 1024 * 1024).setTempDir(context.cacheDir))

    private fun hash(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val bytes = ByteArray(65536)
            while (true) {
                val n = input.read(bytes)
                if (n < 0) break
                digest.update(bytes, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private data class Geometry(val box: PDRectangle, val rotation: Int, val canExpand: Boolean) {
        val width = if (rotation % 180 == 0) box.width else box.height
        val height = if (rotation % 180 == 0) box.height else box.width
        fun extended(margin: Int): PDRectangle {
            val delta = width * margin / 100
            return PDRectangle(box.lowerLeftX - (if (rotation == 180) delta else 0f),
                box.lowerLeftY - (if (rotation == 270) delta else 0f),
                box.width + (if (rotation % 180 == 0) delta else 0f),
                box.height + (if (rotation % 180 != 0) delta else 0f))
        }
        fun point(x: Float, y: Float): Pair<Float, Float> {
            val (u, v) = when (rotation) {
                0 -> x to 1f-y
                90 -> y to x
                180 -> 1f-x to y
                else -> 1f-y to 1f-x
            }
            return box.lowerLeftX + u * box.width to box.lowerLeftY + v * box.height
        }
    }

    private fun geometry(page: PDPage): Geometry {
        val box = page.cropBox
        val media = page.mediaBox
        val equal = box.lowerLeftX == media.lowerLeftX && box.lowerLeftY == media.lowerLeftY &&
            box.upperRightX == media.upperRightX && box.upperRightY == media.upperRightY
        val rotation = (page.rotation % 360 + 360) % 360
        require(box.width > 0 && box.height > 0 && rotation in listOf(0,90,180,270))
        return Geometry(box, rotation, equal)
    }

    private fun managed(page: PDPage): List<Int> =
        page.annotations.mapIndexedNotNull { i, mark ->
            if (mark !is PDAnnotationMarkup || mark.subtype != "Ink") return@mapIndexedNotNull null
            if (mark.cosObject.getInt("CoursiveInk",0) == 1) i else null
        }

    private fun Geometry.normalized(x: Float, y: Float): List<Double> {
        val u=(x-box.lowerLeftX)/box.width
        val v=(y-box.lowerLeftY)/box.height
        val (a,b)=when(rotation){0->u to 1f-v; 90->v to u; 180->1f-u to v; else->1f-v to 1f-u}
        return listOf(a.toDouble(),b.toDouble())
    }

    private fun addInk(doc: PDDocument, page: PDPage, layout: Geometry, stroke: Map<*,*>, margin: Int) {
        val raw = stroke["points"] as List<*>
        require(raw.isNotEmpty())
        val points = raw.map {
            val pair = it as List<*>
            val x = (pair[0] as Number).toFloat()
            val y = (pair[1] as Number).toFloat()
            require(x in 0f..(1f + margin/100f) && y in 0f..1f)
            layout.point(x,y)
        }.toMutableList()
        if (points.all { it == points.first() }) points.add(points.first().let { it.first+.05f to it.second+.05f })
        val argb = (stroke["argb"] as? Number)?.toLong() ?: 0xff1f3b91L
        val width = (stroke["width"] as? Number)?.toFloat() ?: .003f
        require(width.isFinite() && width > 0 && argb in 0..0xffffffffL)
        val rgb = floatArrayOf(((argb shr 16) and 255)/255f, ((argb shr 8) and 255)/255f, (argb and 255)/255f)
        val square = stroke["square"] == true
        val marker = stroke["marker"] == true
        val line = layout.width * width
        val left = points.minOf { it.first } - line
        val bottom = points.minOf { it.second } - line
        val bounds = PDRectangle(left,bottom,points.maxOf { it.first } + line-left,points.maxOf { it.second } + line-bottom)
        val mark = PDAnnotationMarkup()
        mark.cosObject.setName(COSName.SUBTYPE, "Ink")
        mark.cosObject.setInt(COSName.getPDFName("CoursiveInk"),1)
        val pressures = (stroke["pressure"] as? List<*>)?.map { (it as Number).toFloat() }.orEmpty()
        require(pressures.all { it in 0f..1f })
        val identity=stroke["id"] as? String
        if (identity!=null) {
            mark.annotationName="coursive:$identity"
            mark.cosObject.setString(COSName.getPDFName("CoursiveGesture"),stroke["gesture"] as? String ?: identity)
        }
        if (pressures.isNotEmpty()) {
            val values = COSArray()
            pressures.forEach { values.add(COSFloat(it)) }
            mark.cosObject.setItem(COSName.getPDFName("CoursivePressure"), values)
        }
        mark.rectangle = bounds
        mark.isPrinted = true
        mark.color = PDColor(rgb, PDDeviceRGB.INSTANCE)
        mark.cosObject.apply {
            setLong(COSName.getPDFName("CoursiveARGB"), argb)
            setFloat(COSName.getPDFName("CoursiveWidth"), width)
            setInt(COSName.getPDFName("CoursiveSquare"), if (square) 1 else 0)
            setInt(COSName.getPDFName("CoursiveMarker"), if (marker) 1 else 0)
        }
        mark.borderStyle = PDBorderStyleDictionary().apply { this.width = line }
        mark.inkList = arrayOf(points.flatMap { listOf(it.first, it.second) }.toFloatArray())
        val appearance = PDAppearanceStream(doc).apply {
            resources = PDResources()
            bBox = PDRectangle(bounds.width,bounds.height)
        }
        PDPageContentStream(doc, appearance).use { pen ->
            val style = PDExtendedGraphicsState().apply {
                strokingAlphaConstant = (argb shr 24)/255f
                if (marker) blendMode = BlendMode.DARKEN
            }
            pen.setGraphicsStateParameters(style)
            pen.setStrokingColor(rgb[0], rgb[1], rgb[2])
            pen.setLineWidth(line)
            pen.setLineCapStyle(if (square) 2 else 1)
            pen.setLineJoinStyle(1)
            points.zipWithNext().forEachIndexed { i, (a,b) ->
                val p=pressures.getOrNull(i) ?: 1f
                val q=pressures.getOrNull(i+1) ?: p
                pen.setLineWidth(if (marker) line else line*(.35f+.325f*(p+q)))
                pen.moveTo(a.first-left,a.second-bottom)
                pen.lineTo(b.first-left,b.second-bottom)
                pen.stroke()
            }
        }
        mark.appearance = PDAppearanceDictionary().apply { setNormalAppearance(appearance) }
        page.annotations.add(mark)
    }

    private fun navigation(doc: PDDocument, request: Map<*, *>): Map<String, Any> {
        val count = doc.numberOfPages
        require(!doc.isEncrypted && count in 1..5000)
        val query = (request["query"] as? String).orEmpty().trim()
        require(query.length <= 200)
        val items = mutableListOf<Map<String, Any>>()
        if (query.isEmpty()) {
            val pending = java.util.ArrayDeque<PDOutlineItem>()
            val seen = mutableSetOf<Any>()
            doc.documentCatalog.documentOutline?.firstChild?.let { pending.add(it) }
            while (pending.isNotEmpty() && seen.size < 500 && !Thread.currentThread().isInterrupted) {
                val item = pending.pop()
                if (!seen.add(item.cosObject)) continue
                val page = item.findDestinationPage(doc)?.let { doc.pages.indexOf(it) } ?: -1
                if (page in 0 until count) items.add(mapOf("page" to page+1, "title" to item.title.orEmpty().take(200)))
                item.nextSibling?.let { pending.push(it) }
                item.firstChild?.let { pending.push(it) }
            }
            return mapOf("items" to items, "next" to 0)
        }
        val first = request["from"] as? Int ?: 1
        require(first in 1..count)
        val last = minOf(count, first+15)
        val stripper = PDFTextStripper()
        for (page in first..last) {
            if (Thread.currentThread().isInterrupted) throw InterruptedException()
            stripper.startPage = page
            stripper.endPage = page
            val text = stripper.getText(doc)
            val index = text.indexOf(query, ignoreCase = true)
            if (index >= 0) {
                val title = text.substring(maxOf(0,index-36), minOf(text.length,index+query.length+60)).replace('\n',' ')
                items.add(mapOf("page" to page, "title" to title))
            }
        }
        return mapOf("items" to items, "next" to if (last < count) last+1 else 0)
    }

    // The working copy can include a right margin. Text boxes refer to the
    // original sheet, while PDFBox reports positions in the rotated crop.
    private fun textBoxes(doc: PDDocument, number: Int): Map<String, Any> {
        require(!doc.isEncrypted && number in 1..doc.numberOfPages)
        val g = geometry(doc.getPage(number - 1))
        val margin = doc.documentInformation.getCustomMetadataValue(MARGIN)?.toIntOrNull() ?: 0
        val width = g.width / (1 + margin / 100.0)
        val boxes = mutableListOf<Map<String, Any>>()
        val reader = object : PDFTextStripper() {
            override fun writeString(text: String, positions: MutableList<TextPosition>) {
                for (glyph in positions) {
                    if (Thread.currentThread().isInterrupted) throw InterruptedException()
                    val value = glyph.unicode ?: continue
                    if (value.isBlank()) continue
                    require(boxes.size < 20000 && value.length <= 256)
                    val x = glyph.x.toDouble()
                    val y = glyph.y.toDouble()
                    val w = glyph.widthDirAdj.toDouble()
                    val h = glyph.heightDir.toDouble()
                    val bounds = when (g.rotation) {
                        90 -> doubleArrayOf(x, y, x + h, y + w)
                        180 -> doubleArrayOf(x - w, y, x, y + h)
                        270 -> doubleArrayOf(x - h, y - w, x, y)
                        else -> doubleArrayOf(x, y - h, x + w, y)
                    }
                    val left = (bounds[0] / width).coerceIn(0.0, 1.0)
                    val top = (bounds[1] / g.height).coerceIn(0.0, 1.0)
                    val right = (bounds[2] / width).coerceIn(0.0, 1.0)
                    val bottom = (bounds[3] / g.height).coerceIn(0.0, 1.0)
                    if (right > left && bottom > top) {
                        boxes.add(mapOf("text" to value, "x" to left, "y" to top,
                            "w" to right - left, "h" to bottom - top))
                    }
                }
            }
        }
        reader.startPage = number
        reader.endPage = number
        reader.getText(doc)
        return mapOf("boxes" to boxes)
    }

    fun run(context: Context, call: MethodCall): Any {
        PDFBoxResourceLoader.init(context.applicationContext)
        val source = File(call.argument<String>("source")!!).canonicalFile
        val op = call.argument<String>("op")
        if (op == "navigation" || op == "textBoxes") {
            require(source.name == "opening.pdf" && source.parentFile?.name?.startsWith("coursive-pdf-view-") == true
                && source.toPath().startsWith(context.cacheDir.canonicalFile.toPath()))
            if (op == "textBoxes") {
                val page = requireNotNull(call.argument<Int>("page"))
                return load(context, source).use { textBoxes(it, page) }
            }
            val request = call.argument<Map<String, Any>>("edit").orEmpty()
            return load(context, source).use { navigation(it, request) }
        }
        if (op == "render") {
            val page = call.argument<Int>("page")!! - 1
            return load(context, source).use { doc ->
                val sheet = doc.getPage(page)
                val hidden = call.argument<Map<String,Any>>("edit")?.get("hidden") as? List<*>
                for (i in hidden.orEmpty().filterIsInstance<Int>().distinct().sortedDescending())
                    sheet.annotations.removeAt(i)
                val g = geometry(sheet)
                val bitmap = PDFRenderer(doc).renderImage(page, 1400f / max(g.width,g.height))
                try { ByteArrayOutputStream().use {
                    check(bitmap.compress(Bitmap.CompressFormat.PNG,100,it))
                    it.toByteArray()
                } } finally { bitmap.recycle() }
            }
        }
        val dest = File(call.argument<String>("output")!!).canonicalFile
        require(dest != source && dest.parentFile?.name == "courseware" &&
            dest.path.startsWith(context.filesDir.canonicalPath + File.separator))
        return synchronized(saveLock) {
            val layouts = load(context, source).use { doc ->
                require(!doc.isEncrypted && doc.numberOfPages in 1..5000)
                doc.pages.map { geometry(it) }
            }
            val origin = hash(source)
            val exists = dest.isFile
            val revision = if (exists) hash(dest) else ""
            load(context, if (exists) dest else source).use { doc ->
                val metadata = doc.documentInformation
                if (exists) require(metadata.getCustomMetadataValue(ORIGIN) == origin && layouts.size == doc.numberOfPages) {
                    "同名批注文件与原件不匹配"
                }
                val old = if (exists) metadata.getCustomMetadataValue(MARGIN)?.toInt() ?: 0 else 0
                if (op == "info") {
                    val ink = mutableListOf<Map<String,Any>>()
                    if (exists) doc.pages.forEachIndexed { n,page ->
                        for(i in managed(page)){
                            val mark = page.annotations[i] as PDAnnotationMarkup
                            for(line in mark.inkList){
                                val points = (0 until line.size-1 step 2).map { j -> layouts[n].normalized(line[j],line[j+1]) }
                                val attrs = mark.cosObject
                                ink.add(mapOf("page" to n+1,"index" to i,"points" to points,
                                    "id" to (mark.annotationName?.removePrefix("coursive:") ?: "pdf-$n-$i"),
                                    "pressure" to ((attrs.getDictionaryObject(COSName.getPDFName("CoursivePressure")) as? COSArray)?.toFloatArray()?.map { it.toDouble() } ?: emptyList<Double>()),
                                    "gesture" to (attrs.getString(COSName.getPDFName("CoursiveGesture")) ?: mark.annotationName?.removePrefix("coursive:") ?: "pdf-$n-$i"),
                                    "argb" to attrs.getLong(COSName.getPDFName("CoursiveARGB"), 0xff1f3b91L),
                                    "width" to attrs.getFloat(COSName.getPDFName("CoursiveWidth"), .003f).toDouble(),
                                    "square" to (attrs.getInt(COSName.getPDFName("CoursiveSquare"), 0) == 1),
                                    "marker" to (attrs.getInt(COSName.getPDFName("CoursiveMarker"), 0) == 1)))
                            }
                        }
                    }
                    return@use mapOf("ink" to ink,"revision" to revision,"margin" to old,
                    "canExpand" to layouts.all { it.canExpand },
                    "sizes" to layouts.map { listOf(it.width.toDouble(),it.height.toDouble()) })
                }
                require(op == "save")
                val edit = call.argument<Map<String,Any>>("edit")!!
                require(edit["revision"] == revision) { "批注文件已被其他窗口修改" }
                val margin = edit["margin"] as Int
                require(margin in listOf(0,25,50) && margin >= old)
                if (margin != old) {
                    require(layouts.all { it.canExpand }) { "此文件有裁剪区域，无法安全扩边" }
                    doc.pages.forEachIndexed { i, page ->
                        val box = layouts[i].extended(margin)
                        page.mediaBox = box
                        page.cropBox = box
                    }
                }
                val ids=(edit["strokes"] as List<*>).mapNotNull { (it as? Map<*,*>)?.get("id")?.let { id -> "coursive:$id" } }.toSet()
                if (exists) doc.pages.forEach { page ->
                    for (i in managed(page).asReversed()) {
                        if (edit["replaceInk"] == true || page.annotations[i].annotationName in ids) page.annotations.removeAt(i)
                    }
                }
                for (raw in edit["strokes"] as List<*>) {
                    val stroke = raw as Map<*,*>
                    val i = (stroke["page"] as Int)-1
                    addInk(doc, doc.getPage(i), layouts[i], stroke, margin)
                }
                metadata.setCustomMetadataValue(ORIGIN,origin)
                metadata.setCustomMetadataValue(MARGIN,margin.toString())
                val tmp = File.createTempFile(".coursive-pdf-", ".tmp", dest.parentFile)
                try {
                    doc.save(tmp)
                    load(context, tmp).use { check(it.numberOfPages == layouts.size) }
                    val updated = hash(tmp)
                    if (Thread.currentThread().isInterrupted) throw InterruptedException("PDF save cancelled")
                    Os.rename(tmp.path,dest.path)
                    mapOf("revision" to updated)
                } finally { tmp.delete() }
            }
        }
    }
}
