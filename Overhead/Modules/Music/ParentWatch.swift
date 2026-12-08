import Foundation

/// Ties a helper's life to the process that started it, however that process ends (quit, crash,
/// SIGKILL). The helper runs under `/usr/bin/perl -e <watch>`: perl forks a watcher, then execs
/// the helper in its own place (same pid, so signals and the exit status are the helper's). The
/// watcher waits on the helper's stdin, a pipe whose write end only the starter holds: the kernel
/// closes it when the starter dies, the watcher reads EOF and sends SIGTERM to the helper. The
/// watcher leaves on its own once the helper is gone. The vendored adapter script is not edited.
enum ParentWatch {
    static let perl = URL(filePath: "/usr/bin/perl")
    /// How often the watcher checks that the helper still runs, in seconds.
    static let pollSeconds = 0.5

    static let code = """
    my $p = $$; my $w = fork(); die "fork: $!" unless defined $w;
    if ($w == 0) {
        close STDOUT; close STDERR; my $r = ''; vec($r, fileno(STDIN), 1) = 1;
        while (getppid() == $p) {
            my $o = $r;
            if (select($o, undef, undef, \(pollSeconds)) > 0) {
                my $b; my $k = sysread(STDIN, $b, 512);
                if (!$k) { kill('TERM', $p) if getppid() == $p; exit 0; }
            }
        }
        exit 0;
    }
    open(STDIN, '<', '/dev/null'); exec { $ARGV[0] } @ARGV or die "exec $ARGV[0]: $!";
    """

    /// Arguments for `/usr/bin/perl` that run `executable arguments` under the watch.
    static func arguments(executable: URL, arguments: [String]) -> [String] {
        ["-e", code, executable.path] + arguments
    }
}
