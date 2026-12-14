import PDFKit

@main struct SampleCheck {
  @MainActor static func main() throws {
    for id in ["HP_Smart_Tank_510_series", "Second_Queue"] {
      let args = Spool.arguments(
        queue: id, file: URL(fileURLWithPath: "test.pdf"), options: Options())
      precondition(Array(args.prefix(2)) == ["-d", id])
    }
    print("PASS 打印命令使用所选队列")
    let studio = Studio()
    studio.sample()
    precondition(studio.counts == [32])
    for n in [8, 16] {
      studio.o = Options(color: 1, quality: 0, up: n)
      let data = try Renderer.pdf(studio.docs, studio.faces, studio.o)
      precondition(PDFDocument(data: data)?.pageCount == 32 / n)
      try data.write(to: URL(fileURLWithPath: "build/Sample-\(n).pdf"))
      print("PASS 32 页样稿", n, "合一")
    }

    studio.pageMode = .ranges
    studio.o = Options(color: 0, duplex: 1, up: 4)
    for invalid in ["", "0", "9-3", "33", "1,,2", "3-", "1-4, x", "1-4,"] {
      studio.rangeText = invalid
      precondition(!studio.canPrint && studio.plan.fronts.isEmpty && studio.faces.isEmpty)
    }
    studio.rangeText = " 2-5，8, 11–13, 3 "
    precondition(studio.canPrint && studio.chosen?.count == 8)
    precondition(studio.plan.fronts.map { $0.pages } == [[1, 2, 3, 4]])
    precondition(studio.plan.backs.map { $0.pages } == [[7, 10, 11, 12]])
    studio.index = 1
    precondition(studio.isBack && PageRanges.label(studio.focus!.pages) == "8、11–13")
    let data = try Renderer.pdf(studio.docs, studio.faces, studio.o)
    precondition(PDFDocument(data: data)?.pageCount == 2)
    studio.docs.append(studio.docs[0])
    studio.rangeText = "31-34"
    precondition(studio.index == 0 && studio.faces.map { $0.pages } == [[30, 31], [0, 1]])
    precondition(studio.plan.fronts.count == 2 && studio.plan.backs.isEmpty)
    studio.rangeText = "35-36"
    precondition(studio.focus?.doc == 1 && studio.focus?.pages == [2, 3])
    studio.pageMode = .single
    precondition(studio.plan.fronts.count == 1)
    studio.pageMode = .all
    precondition(studio.faces.count == 16)
    print("PASS 页码范围、越界拦截、跨文件、双面拼版及 PDF 输出")
  }
}
