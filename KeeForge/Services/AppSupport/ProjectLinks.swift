import Foundation

/// Where KeeCraft for Mac lives, and what it is based on. Problems with this
/// version must not reach the developers of KeeForge.
enum ProjectLinks {
    static let source = "https://github.com/shatyrko/KeeCraft-mac"
    static let issues = source + "/issues"
    static let help = source + "#readme"
    static let original = "https://github.com/KeeForge/KeeForge"
    static let license = "https://www.gnu.org/licenses/gpl-3.0.html"

    static let about = """
        KeeCraft for Mac is made by Oleksiy Shatyrko. It is a modified version of KeeForge \
        by crazytan and the other KeeForge contributors, who wrote most of it. \
        It is not made or endorsed by them.
        """
    static let copyright = """
        Copyright © 2026 Oleksiy Shatyrko (KeeCraft)
        Copyright © 2026 the KeeForge contributors
        """
    static let warranty = """
        Free software under the GNU General Public License, version 3. \
        It comes with absolutely no warranty.
        """
}
