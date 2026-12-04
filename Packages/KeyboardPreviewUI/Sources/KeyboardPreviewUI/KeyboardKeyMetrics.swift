import UIKit

/// Presentation numbers shared by the live keyboard and the settings preview.
public struct KeyboardKeyMetrics: Equatable {
    public var characterPointSize: CGFloat
    public var functionPointSize: CGFloat
    public var spacePointSize: CGFloat
    public var symbolPointSize: CGFloat
    public var cornerRadius: CGFloat
    public var bold: Bool
    public var rowHeight: CGFloat
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat
    public var groupSpacing: CGFloat
    public var liquidGlassEnabled: Bool

    public init(
        characterPointSize: CGFloat,
        functionPointSize: CGFloat,
        spacePointSize: CGFloat,
        symbolPointSize: CGFloat,
        cornerRadius: CGFloat,
        bold: Bool,
        rowHeight: CGFloat,
        horizontalSpacing: CGFloat,
        verticalSpacing: CGFloat,
        groupSpacing: CGFloat,
        liquidGlassEnabled: Bool
    ) {
        self.characterPointSize = characterPointSize
        self.functionPointSize = functionPointSize
        self.spacePointSize = spacePointSize
        self.symbolPointSize = symbolPointSize
        self.cornerRadius = cornerRadius
        self.bold = bold
        self.rowHeight = rowHeight
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.groupSpacing = groupSpacing
        self.liquidGlassEnabled = liquidGlassEnabled
    }
}
