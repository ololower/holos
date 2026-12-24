import os

/// Журнал Holos у системному журналі macOS. Подивитися:
/// /usr/bin/log show --last 1h --info --predicate 'subsystem == "io.github.ololower.holos"'
/// Розпізнаний текст сюди не пишеться ніколи — лише тривалість, кількість символів, пристрої й помилки.
enum Log {
    static let app = Logger(subsystem: "io.github.ololower.holos", category: "app")
    static let audio = Logger(subsystem: "io.github.ololower.holos", category: "audio")
    static let dictation = Logger(subsystem: "io.github.ololower.holos", category: "dictation")
}
