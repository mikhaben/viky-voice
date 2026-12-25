import SwiftUI

struct ThemeMetrics: Sendable {
    let windowRadius: CGFloat
    let pageInset: CGFloat
    let pageRadius: CGFloat
    let cardRadius: CGFloat
    let compactCardRadius: CGFloat
    let controlRadius: CGFloat
    let chipRadius: CGFloat
    let popupRadius: CGFloat
    let fieldRadius: CGFloat
    let sidebarItemRadius: CGFloat
    let menuRadius: CGFloat
    let menuItemRadius: CGFloat
    let sheetRadius: CGFloat
    let badgeRadius: CGFloat
    let appIconRadius: CGFloat
    let sidebarWidth: CGFloat
    let sidebarRowHeight: CGFloat
    let headerHeight: CGFloat
    let compactHeaderHeight: CGFloat
    let compactTitleScale: CGFloat
    let paneTopPadding: CGFloat
    let paneHorizontalPadding: CGFloat
    let paneBottomPadding: CGFloat
    let sectionGap: CGFloat
    let contentGap: CGFloat
    let cardHorizontalPadding: CGFloat
    let cardVerticalPadding: CGFloat
    let rowVerticalPadding: CGFloat
    let rowMinHeight: CGFloat
    let controlHeight: CGFloat
    let popupHeight: CGFloat
    let fieldHeight: CGFloat
    let closeButtonSize: CGFloat
    let switchWidth: CGFloat
    let switchHeight: CGFloat
    let borderWidth: CGFloat

    var panePadding: EdgeInsets {
        EdgeInsets(
            top: paneTopPadding,
            leading: paneHorizontalPadding,
            bottom: paneBottomPadding,
            trailing: paneHorizontalPadding
        )
    }

    static let folio = ThemeMetrics(
        windowRadius: 34,
        pageInset: 6,
        pageRadius: 28,
        cardRadius: 23,
        compactCardRadius: 18,
        controlRadius: 15,
        chipRadius: 12,
        popupRadius: 16,
        fieldRadius: 15,
        sidebarItemRadius: 17,
        menuRadius: 22,
        menuItemRadius: 11,
        sheetRadius: 26,
        badgeRadius: 6,
        appIconRadius: 14,
        sidebarWidth: 228,
        sidebarRowHeight: 38,
        headerHeight: 78,
        compactHeaderHeight: 52,
        compactTitleScale: 0.6,
        paneTopPadding: 3,
        paneHorizontalPadding: 34,
        paneBottomPadding: 34,
        sectionGap: 26,
        contentGap: 11,
        cardHorizontalPadding: 22,
        cardVerticalPadding: 3,
        rowVerticalPadding: 11,
        rowMinHeight: 62,
        controlHeight: 37,
        popupHeight: 42,
        fieldHeight: 38,
        closeButtonSize: 34,
        switchWidth: 49,
        switchHeight: 29,
        borderWidth: 1
    )

    static let prism = ThemeMetrics(
        windowRadius: 26,
        pageInset: 0,
        pageRadius: 0,
        cardRadius: 17,
        compactCardRadius: 13,
        controlRadius: 11,
        chipRadius: 11,
        popupRadius: 11,
        fieldRadius: 11,
        sidebarItemRadius: 11,
        menuRadius: 16,
        menuItemRadius: 8,
        sheetRadius: 21,
        badgeRadius: 6,
        appIconRadius: 14,
        sidebarWidth: 212,
        sidebarRowHeight: 36,
        headerHeight: 68,
        compactHeaderHeight: 48,
        compactTitleScale: 0.7,
        paneTopPadding: 2,
        paneHorizontalPadding: 29,
        paneBottomPadding: 30,
        sectionGap: 21,
        contentGap: 9,
        cardHorizontalPadding: 19,
        cardVerticalPadding: 2,
        rowVerticalPadding: 10,
        rowMinHeight: 54,
        controlHeight: 34,
        popupHeight: 36,
        fieldHeight: 34,
        closeButtonSize: 30,
        switchWidth: 39,
        switchHeight: 24,
        borderWidth: 1
    )
}
