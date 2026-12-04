import UIKit

/// A drawn sample menu with a canned reading, so Menu Lens can be tried without
/// a camera or an API key. Photos are still looked up for real.
enum DemoMenu {
    private struct Entry {
        let text: String
        let size: CGFloat
        let bold: Bool
        let gapBefore: CGFloat
    }

    private static let entries: [Entry] = [
        Entry(text: "TRATTORIA DEMO", size: 76, bold: true, gapBefore: 110),
        Entry(text: "PIZZA & PASTA", size: 44, bold: true, gapBefore: 90),
        Entry(text: "Margherita 14", size: 54, bold: false, gapBefore: 44),
        Entry(text: "Tomato, mozzarella and basil", size: 34, bold: false, gapBefore: 8),
        Entry(text: "Spaghetti Carbonara 17", size: 54, bold: false, gapBefore: 44),
        Entry(text: "Egg, pecorino and guanciale", size: 34, bold: false, gapBefore: 8),
        Entry(text: "Lasagne al Forno 18", size: 54, bold: false, gapBefore: 44),
        Entry(text: "Nonna's Sunday Special 22", size: 54, bold: false, gapBefore: 44),
        Entry(text: "Ask your server", size: 34, bold: false, gapBefore: 8),
        Entry(text: "SALAD & DESSERT", size: 44, bold: true, gapBefore: 90),
        Entry(text: "Caesar Salad 12", size: 54, bold: false, gapBefore: 44),
        Entry(text: "Tiramisu 9", size: 54, bold: false, gapBefore: 44),
        Entry(text: "Espresso 3", size: 54, bold: false, gapBefore: 44),
    ]

    /// The canned answer: which lines are dishes, and what each one is.
    private static let known: [(line: String, name: String, description: String, photo: String)] = [
        ("Margherita 14", "Margherita", "A Neapolitan pizza topped with tomato, mozzarella and fresh basil.", "Pizza Margherita"),
        ("Spaghetti Carbonara 17", "Spaghetti Carbonara", "Spaghetti in a sauce of egg, pecorino cheese, cured pork cheek and black pepper.", "Carbonara"),
        ("Lasagne al Forno 18", "Lasagne al Forno", "Baked layers of pasta sheets, meat ragù, béchamel and cheese.", "Lasagna"),
        ("Nonna's Sunday Special 22", "Nonna's Sunday Special", "The house special; the menu doesn't say what is in it.", ""),
        ("Caesar Salad 12", "Caesar Salad", "Romaine lettuce and croutons in a dressing of lemon, egg, anchovy and parmesan.", "Caesar salad"),
        ("Tiramisu 9", "Tiramisu", "A chilled dessert of coffee-soaked sponge fingers layered with mascarpone cream and cocoa.", "Tiramisu"),
        ("Espresso 3", "Espresso", "A small, strong coffee brewed under pressure.", "Espresso"),
    ]

    /// The dishes among recognised lines, matched loosely so recognition slips don't lose them.
    static func dishes(in lines: [String]) -> [MenuDish] {
        known.compactMap { item in
            guard let line = lines.max(by: { MenuMatcher.similarity($0, item.line) < MenuMatcher.similarity($1, item.line) }),
                  MenuMatcher.similarity(line, item.line) >= MenuMatcher.sameLine else { return nil }
            return MenuDish(lineText: line, name: item.name, description: item.description, photoSearch: item.photo)
        }
    }

    private static let size = CGSize(width: 1200, height: 1700)

    private static func layout() -> [(entry: Entry, rect: CGRect, attributes: [NSAttributedString.Key: Any])] {
        var y: CGFloat = 0
        return entries.map { entry in
            let font = UIFont(name: entry.bold ? "Georgia-Bold" : "Georgia", size: entry.size) ?? .systemFont(ofSize: entry.size, weight: entry.bold ? .bold : .regular)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor(red: 0.16, green: 0.12, blue: 0.10, alpha: entry.size < 40 ? 0.7 : 1),
            ]
            let textSize = (entry.text as NSString).size(withAttributes: attributes)
            y += entry.gapBefore
            let rect = CGRect(x: entry.bold ? (size.width - textSize.width) / 2 : 130, y: y, width: textSize.width, height: textSize.height)
            y += textSize.height
            return (entry, rect, attributes)
        }
    }

    static let image: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.97, green: 0.95, blue: 0.90, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.62, green: 0.20, blue: 0.16, alpha: 1).setStroke()
            let border = UIBezierPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: 50, dy: 50))
            border.lineWidth = 6
            border.stroke()
            for item in layout() {
                (item.entry.text as NSString).draw(at: item.rect.origin, withAttributes: item.attributes)
            }
        }
    }()

    /// Where each line was drawn. Used if text recognition finds nothing, so the demo still works.
    static var drawnLines: [MenuLine] {
        layout().enumerated().map { index, item in
            MenuLine(index: index, text: item.entry.text, box: CGRect(
                x: item.rect.minX / size.width, y: item.rect.minY / size.height,
                width: item.rect.width / size.width, height: item.rect.height / size.height
            ))
        }
    }

    static var imageSize: CGSize { size }
}
