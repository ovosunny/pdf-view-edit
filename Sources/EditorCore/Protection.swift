import PDFKit

public struct Protection: Equatable {
    public let reader: String
    public let owner: String
    public let mask: UInt
    public init(reader: String, owner: String, mask: UInt) {
        self.reader = reader
        self.owner = owner
        self.mask = mask
    }

    // PDFKit couples editing, assembly and commenting on write. Verify every bit.
    func publish(_ pdf: PDFDocument, at url: URL, pages: [Sheet], outline: [Bookmark]) throws {
        guard !owner.isEmpty, owner != reader,
              let bytes = pdf.dataRepresentation(options: [
                PDFDocumentWriteOption.ownerPasswordOption: owner,
                PDFDocumentWriteOption.userPasswordOption: reader,
                PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: mask)
              ]) else { throw PDFError.exportFailed }
        try bytes.write(to: url, options: .withoutOverwriting)
        guard let check = PDFDocument(url: url), check.isEncrypted,
              check.isLocked == !reader.isEmpty,
              (!check.isLocked || check.unlock(withPassword: reader)),
              !check.isLocked, check.accessPermissions.rawValue == mask,
              check.pageCount == pages.count,
              pages.indices.allSatisfy({ check.page(at: $0) != nil }),
              !pages.hasRedactions || (check.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let admin = PDFDocument(url: url), admin.unlock(withPassword: owner),
              admin.permissionsStatus.rawValue == 2 else { throw PDFError.exportFailed }
        try Bookmark.verify(outline, pages: pages, reopened: check)
    }
}
