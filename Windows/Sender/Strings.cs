using System.Globalization;

namespace BTMix.Sender;

/// UI text in English, Simplified Chinese, Japanese and Spanish, picked from the Windows display language.
/// Kept in code rather than .resx so the single-file exe needs no satellite assemblies.
static class L
{
    enum Lang { En, Zh, Ja, Es }

    static readonly Lang Current = Pick(CultureInfo.CurrentUICulture);

    static Lang Pick(CultureInfo c)
    {
        // Traditional Chinese falls back to English, as on iPhone.
        if (c.TwoLetterISOLanguageName == "zh")
            return c.Name is "zh-TW" or "zh-HK" or "zh-MO" || c.Name.StartsWith("zh-Hant") ? Lang.En : Lang.Zh;
        return c.TwoLetterISOLanguageName switch { "ja" => Lang.Ja, "es" => Lang.Es, _ => Lang.En };
    }

    /// A UI font that has the glyphs for the current language.
    public static string FontName => Current switch
    {
        Lang.Zh => "Microsoft YaHei UI",
        Lang.Ja => "Yu Gothic UI",
        _ => "Segoe UI",
    };

    /// Looks up English text; `{0}`-style arguments are filled in after translation.
    public static string T(string en, params object[] args)
    {
        var s = Current == Lang.En || !Table.TryGetValue(en, out var t) ? en
            : Current switch { Lang.Zh => t.Zh, Lang.Ja => t.Ja, _ => t.Es };
        return args.Length == 0 ? s : string.Format(CultureInfo.CurrentCulture, s, args);
    }

    static readonly Dictionary<string, (string Zh, string Ja, string Es)> Table = new()
    {
        ["SoundBridge is already running. Look for its icon in the notification area of the taskbar."] = (
            "SoundBridge 已在运行，请查看任务栏右侧的托盘图标。",
            "SoundBridge はすでに実行中です。タスクバー右側の通知領域のアイコンを確認してください。",
            "SoundBridge ya se está ejecutando. Busca su icono en el área de notificación de la barra de tareas."),
        ["SoundBridge Sender"] = ("SoundBridge 发送端", "SoundBridge Sender", "SoundBridge Sender"),
        ["Send Sound"] = ("发送声音", "音を送信", "Enviar sonido"),
        ["Mute This Computer While Sending"] = ("发送时让这台电脑静音", "送信中はこのコンピュータを消音", "Silenciar este ordenador al enviar"),
        ["Stay Muted After Disconnecting"] = ("断开后保持静音", "切断後も消音を維持", "Seguir en silencio al desconectar"),
        ["Open at Sign-in"] = ("登录时启动", "サインイン時に開く", "Abrir al iniciar sesión"),
        ["Can't find a device? Enter its IP address; separate several with commas"] = (
            "找不到设备？输入 IP 地址，多台用逗号分隔",
            "デバイスが見つからない場合は IP アドレスを入力（複数はカンマ区切り）",
            "¿No encuentras un dispositivo? Escribe su IP; separa varias con comas"),
        ["Name Shown on Devices"] = ("在设备上显示为", "デバイスでの表示名", "Nombre visible"),
        ["Play in Sync on All Devices"] = ("多台设备同步播放", "すべてのデバイスで同期再生", "Reproducir en sincronía"),
        ["One computer can send to several iPhones and iPads."] = (
            "一台电脑可以同时发给多台 iPhone 和 iPad。",
            "1 台のコンピュータから複数の iPhone や iPad に送れます。",
            "Un ordenador puede enviar a varios iPhone y iPad a la vez."),
        ["Copy Pairing Link"] = ("复制配对链接", "ペアリングリンクをコピー", "Copiar enlace de emparejamiento"),
        ["Reset Pairing Code…"] = ("重置配对码…", "ペアリングコードをリセット…", "Restablecer código de emparejamiento…"),
        ["All paired iPhones and iPads will be disconnected and must scan the new QR code to receive again. Use this if the code has leaked."] = (
            "已配对的 iPhone / iPad 都会断开，要重新扫描新的二维码才能继续接收。配对码泄露时使用。",
            "ペアリング済みの iPhone / iPad はすべて切断され、新しい QR コードをスキャンするまで受信できなくなります。コードが漏れた場合に使用してください。",
            "Todos los iPhone y iPad emparejados se desconectarán y tendrán que escanear el nuevo código QR para volver a recibir. Úsalo si el código se ha filtrado."),
        ["Reset Pairing Code?"] = ("重置配对码？", "ペアリングコードをリセットしますか？", "¿Restablecer el código de emparejamiento?"),
        ["Scan with SoundBridge on your iPhone or iPad. Only let people you trust scan it: they can hear this computer."] = (
            "用 iPhone 或 iPad 上的 SoundBridge 扫描。只给你信任的人扫，扫过的人能听到这台电脑的声音。",
            "iPhone または iPad の SoundBridge でスキャンしてください。スキャンした人はこのコンピュータの音を聴けるため、信頼できる人にだけ見せてください。",
            "Escanéalo con SoundBridge en tu iPhone o iPad. Muéstralo solo a personas de confianza: podrán oír este ordenador."),
        ["Check for Updates Automatically"] = ("自动检查更新", "アップデートを自動的に確認", "Buscar actualizaciones automáticamente"),
        ["Version {0} is available. Update now"] = ("有新版本 {0}，立即更新", "バージョン {0} が利用可能です。今すぐアップデート", "La versión {0} está disponible. Actualizar ahora"),
        ["Updating…"] = ("正在更新…", "アップデート中…", "Actualizando…"),
        ["Couldn't update automatically. Download it…"] = ("自动更新失败，点此下载…", "自動アップデートに失敗しました。ダウンロード…", "No se pudo actualizar automáticamente. Descargar…"),
        ["App version {0}"] = ("App 版本 {0}", "アプリのバージョン {0}", "Versión de la app {0}"),
        ["Open"] = ("打开", "開く", "Abrir"),
        ["Quit"] = ("退出", "終了", "Salir"),
        ["Can't capture sound: {0}"] = ("无法采集声音：{0}", "音をキャプチャできません：{0}", "No se puede capturar el sonido: {0}"),
        ["Waiting to Pair"] = ("等待配对", "ペアリング待ち", "Esperando emparejamiento"),
        ["Looking for iPhone / iPad"] = ("正在查找 iPhone / iPad", "iPhone / iPad を検索中", "Buscando iPhone / iPad"),
        ["Sending Paused"] = ("已暂停发送", "送信を一時停止中", "Envío en pausa"),
        ["Not Sending"] = ("没有在发送", "送信していません", "No se está enviando"),
        ["Sending to {0}"] = ("正在发送到 {0}", "{0} に送信中", "Enviando a {0}"),
        ["Sending to {0} devices"] = ("正在发送到 {0} 台设备", "{0} 台のデバイスに送信中", "Enviando a {0} dispositivos"),
        ["Device found. Scan the QR code below with it."] = (
            "找到了设备，请用它扫描下面的二维码",
            "デバイスが見つかりました。そのデバイスで下の QR コードをスキャンしてください。",
            "Dispositivo encontrado. Escanea con él el código QR de abajo."),
        ["Open SoundBridge on your iPhone or iPad and join the same network."] = (
            "请在 iPhone 或 iPad 上打开 SoundBridge，并连接同一局域网",
            "iPhone または iPad で SoundBridge を開き、同じネットワークに接続してください。",
            "Abre SoundBridge en tu iPhone o iPad y conéctate a la misma red."),
        ["Check the devices to send to"] = ("勾选要发送的设备", "送信先のデバイスにチェックを入れてください", "Marca los dispositivos a los que enviar"),
        ["Unchecked devices get no sound"] = ("未勾选的设备收不到声音", "チェックのないデバイスには音が届きません", "Los dispositivos sin marcar no reciben sonido"),
        ["{0} more not paired"] = ("另有 {0} 台未配对", "ほかに未ペアリング {0} 台", "{0} más sin emparejar"),
        ["Not sending"] = ("不发送", "送信しない", "No se envía"),
        ["Turned off on the device"] = ("对方已关闭此来源", "デバイス側でオフ", "Desactivado en el dispositivo"),
        ["Buffer {0:0} ms · Lost {1}"] = ("缓冲 {0:0} ms · 丢包 {1}", "バッファ {0:0} ms · ロス {1}", "Búfer {0:0} ms · Perdidos {1}"),
    };
}
