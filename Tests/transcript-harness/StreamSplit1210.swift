import AppKit

// In a streamed answer a bold paragraph, once in the text, stood
// twice in a row. The text below is that answer as the chat file keeps it (chat dc4d82b2, message 10). A delta that
// ended on the first character of a line («-» of «- House») let that unfinished line decide a block boundary: «-»
// alone starts a new block, so the bold paragraph was committed as finished; the next delta made it «- House», a list
// item that belongs to the same group, and the group came back open and was drawn again under the committed copy.
extension Harness {
    static let tasksAnswer = """
Во входящих 30 штук. Все в `~/Inbox`, в «Избранном» после прошлого разбора ничего нового нет.

**Входящие**

09.12
1. Ссылка на YouTube (`HORVyR_ZtI8`), без слов.
2. Запись экрана, 12:59.

10.12
3. Запись экрана, 06:04.
4. Ambo, 07:09: выделение цветом из системных настроек, во всех приложениях («по-моему, там и так уже всё сделано идеально… это на будущее»). Рядом 6 скриншотов, 07:07–07:09.
5. Ambo, 08:10: перед выпуском доработать настройки (все модели, GitHub, автозапуск, приветственное окно, рабочая папка, свои провайдеры). Выпустить к 20-м числам декабря. Рядом скриншот 08:08.
6. Ambo, 08:30: отправка только по Command Return, Return и Shift Return дают новую строку. Позже вынести это в настройки.
7. Ambo, 09:58: честные статусы («думает, делает, ждёт, спит»), как в официальных приложениях.
8. Merum и Ambo, 09:59: Mac App Store плюс iPhone и iPad до конца года, а сайт и GitHub остаются.
9. Vataga, 10:01: письмо команде с предложением минималистичной версии терминала, показать его настройку. Рядом скриншот 10:01.
10. Заметки, 10:02: выгрузить все книги из Notes в базу (годы, авторы, прочитано или нет), сначала задать ему вопросы.
11. Ambo, 10:06: лимиты всех агентов (Gemini, Claude, Codex) в реальном времени, из официальных источников. Рядом скриншот 10:05.
12. Ambo, 10:20: карточки чатов узкие и тесные, нужно найти ширину между текущей и Siri AI. Похвалил: двойной клик возвращает обычную ширину, так нужно сделать во всех приложениях. Рядом 6 скриншотов, 10:18–10:19.
13. Vataga, 11:02: сжатие стакана (Cmd 1–5, колесо) должно сразу применяться ко всем монетам. Рядом скриншоты 11:00–11:02.
14. 11:03: по Cmd-Tab перестал открываться Mission Control, вместо него обычный переключатель.

**Задачи (8)**

- House: поставить на мамин iPhone вечером, убрать веб-иконку «Будинок» и страницу house.geragaraza.com.
- Merum: зависание на несколько секунд при переключении заметок.
- Unwindow 0.2: правки готовы, не выпущен, каталоги ждут скрина со сценой.
- Сайт: следующий живой блок — HoldQ.
- Стиль письма: разобрать концовки рассказов, взять цитаты из Notes «Books», пересобрать скилл.
- Vataga: создать субаккаунт Binance в кабинете.
- TTS: решить, входит ли словарь произношений в выпуск.
- Картинки приложений: перенести съёмку в тестовую машину.

Пункт 14 похож на быструю поломку, его стоит взять первым.
"""

    /// The answer streamed with a delta ending on each line's first character (every unfinished line a flush sees),
    /// then compared with a fresh render of the same message.
    func checkStreamSplit() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let source = Self.tasksAnswer
        // Cut after the first character of every line: «-», «*», «1», «0» alone.
        var cuts: [String.Index] = []
        var i = source.startIndex
        while let nl = source[i...].firstIndex(of: "\n") {
            let next = source.index(after: nl)
            if next < source.endIndex { cuts.append(source.index(after: next)) }
            i = next
        }
        let (window, view) = makeWindow(width: 900, height: 700, dark: false)
        view.load([msg(.user, "Что в задачах и входящих?")])
        view.beginAssistant()
        var from = source.startIndex
        for c in cuts + [source.endIndex] where c > from {
            view.appendAssistant(String(source[from..<c]))
            from = c
            pump(window, view, 0.04)   // past the 30 ms flush
        }
        view.endAssistant()
        pump(window, view)
        let streamed = view.debugTextView.textStorage?.string ?? ""
        let (w2, fresh) = makeWindow(width: 900, height: 700, dark: false)
        fresh.load([msg(.user, "Что в задачах и входящих?"), msg(.assistant, source)])
        let freshText = fresh.debugTextView.textStorage?.string ?? ""
        let count = streamed.components(separatedBy: "Задачи (8)").count - 1
        print("stream split: «Задачи (8)» drawn \(count) time(s) after streaming with \(cuts.count) line-start cuts; equals a fresh render: \(streamed == freshText)")
        expect(count == 1, "stream split: «Задачи (8)» drawn \(count) times")
        expect(streamed == freshText, "stream split: the streamed answer differs from a fresh render of the same text")
        capture(view, to: (ProcessInfo.processInfo.environment["SHOTS"] ?? "/tmp/ambo-shots") + "/stream-split.png")
        window.close()
        w2.close()
    }
}
