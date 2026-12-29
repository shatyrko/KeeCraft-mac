import Foundation

/// Where KeeWarden for Mac lives, and what it is based on. Problems with this
/// version must not reach the developers of KeeForge.
enum ProjectLinks {
    static let source = "https://github.com/shatyrko/KeeWarden-mac"
    static let issues = source + "/issues"
    static let help = source + "#readme"
    static let original = "https://github.com/KeeForge/KeeForge"
    static let license = "https://www.gnu.org/licenses/gpl-3.0.html"

    static let about = """
        Works with KeePass databases. Not connected to Bitwarden or KeePass.

        KeeWarden for Mac is made by Oleksiy Shatyrko. It is a modified version of KeeForge \
        by crazytan and the other KeeForge contributors, who wrote most of it. \
        It is not made or endorsed by them.
        """
    static let copyright = """
        Copyright © 2026 Oleksiy Shatyrko (KeeWarden)
        Copyright © 2026 the KeeForge contributors
        """
    static let warranty = """
        Free software under the GNU General Public License, version 3. \
        It comes with absolutely no warranty.
        """
}
