# Hilfe zu Zadur auf iPhone und iPad

Zadur ist ein Schreibprogramm für Romane und Erzählungen. Jede Version, die du sicherst, bleibt im Buch erhalten. Mit einem eigenen Server gleichst du deine Bücher mit dem Mac und mit anderen ab.

## Kontakt

Für Fragen, Fehler und Wünsche schreib eine E-Mail an **[E-Mail-Adresse eintragen]**.

Hilfreich sind dabei drei Angaben:
- welches Gerät du benutzt (iPhone oder iPad)
- welche Version von Zadur du hast. Sie steht in Zadur in der Bücherliste ganz unten, unter „Über Zadur“.
- was du gerade getan hast, als der Fehler kam

Testest du Zadur über TestFlight, kannst du auch dort Rückmeldung geben. Öffne die App „TestFlight“, wähle Zadur und schick dein Feedback ab. Oder mach in Zadur ein Bildschirmfoto: Beim Teilen bietet dir iOS an, es mit einer Notiz als Feedback zu senden.

## Häufige Fragen

**Brauche ich einen Server?**
Nein. Tippe auf „Neues Buch …“ und schreib los. Jede Version, die du mit „Version sichern“ festhältst, bleibt im Buch erhalten, und „Verlauf“ zeigt sie dir. Einen Server kannst du jederzeit später verbinden.

**Wo liegen meine Bücher?**
In der App „Dateien“ unter „Auf meinem iPhone › Zadur“, auf dem iPad unter „Auf meinem iPad › Zadur“. Das Backup deines Geräts sichert sie mit. Ein Buch ohne Server gibt es nur auf diesem Gerät. Löschst du Zadur, ist es weg.

**Wie sichere ich meine Bücher?**
Öffne das Buch, tippe auf seinen Titel und dann auf „Kopie und Backups › Backups …“. Wähle einen Ordner, der nicht nur auf diesem Gerät liegt, zum Beispiel in iCloud Drive. Schalte „Einmal am Tag von selbst“ ein, dann legt Zadur dort jeden Tag, an dem du schreibst, eine ZIP-Datei mit dem ganzen Buch ab. Zurück holst du ein Buch in den Einstellungen der Bücherliste mit „Backup wiederherstellen …“. Das geht auch mit Backups vom Mac.

**Wie bekomme ich mein Buch als PDF, E-Book oder Word-Datei?**
Öffne das Buch, tippe auf seinen Titel und dann auf „Exportieren …“. Es gibt ein PDF als Manuskript zum Ausdrucken, ein PDF im Buchsatz, ein E-Book (ePUB), eine Word-Datei und reines Markdown. Die fertige Datei kannst du ansehen, teilen oder in „Dateien“ sichern. Ein E-Book teilst du zum Lesen mit der App „Bücher“. Zadur sichert vor jedem Export eine Version. Der Verlauf zeigt dir später, welcher Text in der Datei steht.

**Wie verbinde ich einen Server?**
Lege auf dem Server ein leeres Repository an, ohne README. Bei Gitea geht das über „Neues Repository“. Tippe dann in Zadur bei deinem Buch auf „Mit Server verbinden“ und gib die Adresse des Repositorys ein, die mit `https://` beginnt. Du meldest dich mit deinem Benutzernamen und einem Zugangs-Token an. Das Token legst du in Gitea unter Einstellungen › Anwendungen an.

**Zadur fragt nach dem Zertifikat meines Servers.**
Am Zertifikat erkennt Zadur, dass wirklich dein Server antwortet. Viele private Server stellen es sich selbst aus, und das kann dein Gerät nicht von sich aus prüfen. Vergleiche dann einmal den Fingerabdruck, den Zadur zeigt, mit dem deines Servers. Betreut ihn jemand anders, frag dort danach. Stimmen beide überein, tippe auf „Diesem Zertifikat vertrauen“. Zadur fragt erst wieder, wenn sich der Server mit einem anderen Zertifikat ausweist. Hast du damit nicht gerechnet, brich ab: In einem WLAN mit Anmeldeseite, etwa im Hotel, musst du dich meist nur zuerst dort anmelden. Unter „Einstellungen › Server › Zertifikate“ nimmst du deine Zustimmung zurück.

**Wann gleicht Zadur mit dem Server ab?**
Von selbst, wenn du ein Buch öffnest oder schließt, nach dem Sichern und wenn du die App verlässt. Neben der Wörterzahl steht, wann das zuletzt geklappt hat. Muss etwas von dir kommen, steht es darüber, zum Beispiel „Neues vom Server holen“: Dann hast du hier Text, der noch in keiner Version steht, und Zadur wartet auf dich. Ist der Server nicht erreichbar, schreibst du einfach weiter, Zadur versucht es später noch einmal. In den Einstellungen kannst du „Von selbst abgleichen“ ausschalten.

**Der Text ist mir zu klein.**
Zadur richtet sich nach der Textgröße deines Geräts (Einstellungen › Anzeige & Helligkeit › Textgröße). Größer oder kleiner stellst du ihn in Zadur unter „Textgröße im Buch“ ein, beim Schreiben auch über den Titel der Szene.

**Wie zeige ich, dass ein Text von mir ist und wann es ihn gab?**
Schalte in den Einstellungen unter „Signatur & Zeitstempel“ beides ein. Zadur unterschreibt dann jede Version. Täglich bei der ersten gesicherten Version und bei jedem Meilenstein holt es außerdem einen Zeitstempel von unabhängigen Diensten. Unter „Verlauf“ tippst du im Abschnitt „Versionen des Buchs“ auf eine Version und dann auf „Nachweis sichern …“. Den Ordner kann jeder ohne Zadur prüfen. Wie das geht, steht in der Datei „LIESMICH.txt“.

**Ich habe auf zwei Geräten dieselbe Stelle geändert.**
Beim „Abgleichen“ zeigt dir Zadur beide Fassungen und fragt, welche bleiben soll. Du kannst auch beide behalten oder die Stelle neu formulieren. Mit „Später“ entscheidest du es ein andermal. Bis dahin ändert sich nichts.

**Die Testversion öffnet sich nicht mehr.**
Testversionen laufen bei TestFlight nach 90 Tagen ab. Öffne die App „TestFlight“ und installiere die neueste Version von Zadur.

## Mehr

- [Datenschutz](privacy.md)
- Zadur ist freie Software unter der GNU General Public License, Version 3 oder neuer. Den Quelltext findest du [hier im Repository](https://github.com/BooneyNoobington/stet).
