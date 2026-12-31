# Pocket Studio – AI Video Creator

Native iPhone-App für iOS 26 mit deutscher SwiftUI-Oberfläche, Liquid Glass und lokaler Medienverarbeitung. Der Projektstand ist für die erste Prüfung in Xcode vorbereitet. Ein Build mit Apple SDK, ein Test auf einem iPhone und eine native Vorschau stehen aus. Die Linux-Prüfungen weiter unten decken nur einen Teil des Systems ab.

## Version 2.1 und Übergabe an Ditto

| Variante | Scheme | Konfiguration | Kontozugriff |
| --- | --- | --- | --- |
| Produktion | PocketStudio | Release | `Service.localTest = false`, https://pocket-studio-auth.joelminther1.workers.dev |
| Editor ohne Server | PocketStudioLocal | Local | `POCKET_LOCAL`, keine Kontoanfragen, keine Owner-Rechte, keine echten Credits |
| Onboarding-Test | PocketStudioTour | Local | lokaler Testmodus |

Für den Offline-Test „Studio ausprobieren“ wählen. Vor dem Flugmodus iCloud-Videos lokal laden. Die Testversion in der Oberfläche heißt „Pocket Local“. Beide IPAs haben dieselbe Bundle-ID und ersetzen einander beim Update. Test-IPA nur intern weitergeben. Der normale Debug-Build verwendet wie Release den Live-Server. Es gibt keinen Schalter im Produktivbuild. Das [Backend](Server/README.md) ist vom Medienpfad getrennt. Nur die Anmeldung und die serverseitigen Kontoaktionen brauchen im Produktivbuild die Verbindung. Keine Setup-Geheimnisse oder Aktivierungscodes an Ditto geben.

**Bestehende Projekte erhalten.** SwiftData-Modell, Ordnerstruktur und Bundle-ID bleiben gleich. Die neuen Felder im Schnittplan sind optional. Vor dem Update ein Gerätebackup erstellen und die vorhandene App nicht löschen. Bei Signulous dieselbe Bundle-ID, Signieridentität und App-Gruppe beibehalten. Eine Neuinstallation oder geänderte Identität kann den Zugriff auf den bisherigen App-Container und den Schlüsselbund verhindern.

**Ditto-Build.** Xcode 26, Scheme `PocketStudio`, Konfiguration Release, generisches iOS-Gerät, Bundle-ID `studio.pocket.creator`, Version 2.1 (3). Für die unsignierte IPA im Stammordner auf einem Mac ausführen.

```bash
set -euo pipefail
out="$(mktemp -d)"
xcodebuild build -project PocketStudio.xcodeproj -scheme PocketStudio \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$out/DerivedData" CODE_SIGNING_ALLOWED=NO
mkdir "$out/Payload"
ditto "$out/DerivedData/Build/Products/Release-iphoneos/PocketStudio.app" "$out/Payload/PocketStudio.app"
xcrun lipo "$out/Payload/PocketStudio.app/PocketStudio" -verify_arch arm64
ditto -c -k --keepParent "$out/Payload" "$out/PocketStudio-unsigned.ipa"
unzip -tq "$out/PocketStudio-unsigned.ipa"
echo "$out/PocketStudio-unsigned.ipa"
```

Für die zweite IPA denselben Block mit frischem Ausgabeordner ausführen. Dabei `-scheme PocketStudioLocal -configuration Local`, den Produktpfad `Local-iphoneos/PocketStudio.app` und den Archivnamen `PocketStudioLocal-unsigned.ipa` verwenden. Eine explizite Angabe von Release würde das Local-Scheme überschreiben. Die Signierung übernimmt Joel. Keine Zertifikate oder Zugangsdaten ins Repository legen.

## Einstieg in Xcode

1. Auf einem Mac mit Xcode 26 oder neuer und dem iOS-26-SDK `PocketStudio.xcodeproj` öffnen. Das gemeinsame Scheme heißt `PocketStudio`.
2. Im App-Target unter Signing & Capabilities ein eigenes Team und für bestehende Installationen die Bundle-ID unverändert lassen. Das Projekt verwendet automatische Signierung und generiert die Info.plist aus den Build-Einstellungen.
3. Ein iPhone mit iOS 26 oder einen installierten Simulator wählen. Mit ⌘R starten und mit ⌘U die Tests ausführen. Für lokale KI, Berechtigungen und Hardware-Encoder ein echtes Gerät verwenden.
4. Zum Einstieg lässt sich `Tests/Fixture.mp4` über Dateien importieren. Die Datei enthält ein bewegtes Testmuster und einen Prüfton mit Pause. Für Untertitel wird ein eigenes Video mit Sprache benötigt.

Die iPhone-App nutzt Apple-Frameworks und enthält keine API-Schlüssel, In-App-Käufe oder Wasserzeichen. Python und FFmpeg sind nur für den separaten Kontrolltest nötig.

Für die Kommandozeile zuerst ein installiertes Ziel ermitteln.

```sh
xcodebuild -project PocketStudio.xcodeproj -scheme PocketStudio -showdestinations
xcodebuild test -project PocketStudio.xcodeproj -scheme PocketStudio \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO
```

Den Gerätenamen an die lokale Liste anpassen. Das Projekt ist auf Swift-Sprachmodus 5 mit dem aktuellen SDK eingestellt.

## Ein Video schneiden

- Auf der Startseite ein Projekt anlegen und Videos in gewünschter Reihenfolge aus Fotos oder Dateien auswählen. Der Name oben ist editierbar. Der Pfeil links schließt das Projekt.
- Ein Segment in der Timeline antippen, die Abspielmarke mit dem Schieberegler setzen und **Teilen** wählen. An beiden Seiten des Schnitts müssen mindestens 0,1 Sekunden bleiben. Die horizontale Werkzeugleiste lässt sich scrollen.
- **Clip** öffnet die Quellgrenzen, Tempo von 0,25× bis 4×, Lautstärke, Bildfüllung, Fokus, zwei linear interpolierte Zoom-Keyframes, Schwarzblende und Farbregler. **Zurück** und **Vor** verschieben das gewählte Segment um einen Platz.
- **Einfügen** ergänzt Videodateien, Musik, Töne, Logos, Bilder, Text, manuelle Untertitel oder Emoji-Sticker. Die Timeline gruppiert Ebenen nach Typ und legt überlappende Elemente in weitere Zeilen. Eine Ebene antippen, um Zeitbereich und Darstellung zu ändern.
- **Sprache +** senkt alle zusätzlich importierten Audiospuren konstant um rund 12 dB ab. Die Tonspur des Videos bleibt unverändert. Eine automatische Erkennung einzelner Sprachpausen für den Musikpegel ist nicht enthalten.
- Das Format rechts neben der Wiedergabe wechselt zwischen Hochformat, Querformat und Quadrat. Im Modus „Ganzes Bild einpassen“ können schwarze Ränder entstehen.
- Änderungen landen laufend in SwiftData. Die letzten 60 Bearbeitungsschritte sind innerhalb der offenen Sitzung rückgängig zu machen. Zusammenhängende Reglerbewegungen werden gruppiert. Nach dem Schließen bleiben die Ergebnisse erhalten, die Undo-Historie endet.

**Zeitbezug beachten.** Es gibt eine fortlaufende Video-Hauptspur und unabhängige zeitbasierte Ebenen für Ton, Bilder, Sticker, Texte und Untertitel. Diese Ebenen bleiben bei manuellen Änderungen der Videospur auf ihren Projektzeiten. Untertitel deshalb möglichst nach dem Feinschnitt erstellen oder die Zeiten korrigieren. Gleichzeitig laufende Videobilder, Mehrkamera-Synchronisation, freie Keyframe-Kurven und Überblendungen zwischen zwei gleichzeitig sichtbaren Clips sind nicht implementiert.

## KI-Schnitt und Untertitel

**KI-Schnitt** öffnet die sechs Stilprofile. Die Vorlagen auf dem Startbildschirm der Vorlagen setzen diese Parameter vor der Analyse. Die App wertet die ausgewählten Quellbereiche in Originalgeschwindigkeit aus. Eine normale Übernahme ersetzt bisherige Ebenen und Effekte. Die Vorschau verändert das Projekt erst beim Übernehmen. Über **Nur Untertitel erneuern** bleiben die übrigen Ebenen, Effekte und das Tempo bestehen.

1. AVAssetReader liest PCM-Puffer. Pro halber Sekunde ermittelt die App den höchsten gemessenen Effektivpegel. Die Stille-Schwelle hängt vom Spitzenwert ab.
2. Für Deutsch oder Englisch wird nach Freigabe mit Speech ausschließlich lokal transkribiert. Die Sprache wird im Profil oder im Schnittdialog gewählt. Die App teilt lange Aufnahmen dazu in maximal 48 Sekunden lange Audioabschnitte. Wortgrenzen an diesen Stellen können ungenau sein. Nicht erfolgreich transkribierte Blöcke werden in der Übersicht gezählt.
3. Zweimal pro Sekunde wird ein verkleinertes Bild ausgewertet. Helligkeit und Unterschiede zwischen Grauwert-Rastern liefern Anhaltspunkte für Leerstellen und Szenenwechsel. Vision sucht ungefähr jede Sekunde und bei starken Bildwechseln nach Gesichtern.
4. Die App kombiniert Bildwechsel, Tonpegel und verfügbare Wortzeiten. Sie puffert Schnittgrenzen, schützt erkannte Wörter bei Szenenschnitten und kann häufige Fülllaute und nahe Wortdopplungen entfernen. Die sechs Profile ändern unter anderem Zoom, Gewichtung der Bildwechsel, Blenden und Untertitelanimation.
5. Die Übersicht enthält die ermittelten Messwerte. Fortschritt bezieht sich auf verarbeitete Analyseabschnitte. Beim Abbrechen bleibt der bisherige Schnitt erhalten. Bei fehlender Spracherkennung arbeiten Bild- und Tonanalyse weiter. Manuelle Untertitel bleiben verfügbar.

Die Auswahlregeln sind Heuristiken. Sie können beabsichtigte Wiederholungen und dramaturgische Pausen entfernen. Es gibt keine semantische Prüfung beliebiger Versprecher. Die optionale Gesichtsverfolgung interpoliert geglättete Positionen des jeweils größten erkannten Gesichts. Der Verlauf bleibt beim Teilen an den Quellzeiten verankert. Auf Wunsch lässt sich die Verfolgung lösen. Bei Gruppen wird der aktive Sprecher nicht zuverlässig identifiziert.

Untertitel lassen sich in der Timeline öffnen. Die Hervorhebung folgt den von Speech gelieferten Segmenten, die mehrere Wörter umfassen können. Wortzeiten sind einzeln korrigierbar. Ändert sich beim Umschreiben die Wortanzahl, werden die nicht mehr passenden Wortmarken entfernt. Untertitel bleiben als Text sichtbar. Der MP4-Export brennt sichtbare Ebenen ein. SRT enthält nur Text und Zeitangaben.

## Shorts und Creator-Werkzeuge

- **Shorts** bewertet überlappende Zeitfenster anhand von Ton, Bildänderungen, Gesichtern und erkannten Wörtern. Pro Quelle werden bis zu fünf nicht überlappende Vorschläge in 9:16 ausgewählt. Die Ziellänge beträgt 10 bis 90 Sekunden. Randstücke und kurze Quellen können kürzer ausfallen. Die ersten bis zu acht erkannten Sprachsegmente dienen als extraktiver Hook und Titel. Ohne Transkript erhält der Clip eine Nummer.
- Über **Als eigenes Projekt sichern** mehrere Vorschläge nacheinander speichern und anschließend unter **Projekte** einzeln öffnen und exportieren. Jedes Projekt erhält unabhängige Medienkopien, wofür Platz in Größe der Quelldateien erforderlich sein kann.
- **KI-Studio → Skripte, Hooks & Teleprompter** nutzt bei Verfügbarkeit Apple Foundation Models. Bei fehlender Unterstützung sind lokale Schreibvorlagen als solche ausgewiesen. Texte vor Veröffentlichung prüfen. Das letzte Manuskript wird lokal gespeichert und beim Erstellen eines neuen Textes ersetzt.
- **Thumbnail** verwendet ein Standbild der Originalquelle am gewählten Zeitpunkt. Text, Form und Anordnung sind veränderbar. Ausgabe als 1280 × 720 PNG. Der Bildausschnitt kann von der bearbeiteten Timeline abweichen.

## Export und Datenschutz

Die Vorschau und der Export benutzen eine gemeinsame AVMutableComposition mit Core-Image-Filtern und Audiomix. Die Bearbeitungsvorschau hat eine kurze Kante von 540 Pixeln. Ein begrenzter Cache hält gerenderte Textvarianten vor. Die Plattformmarkierungen sind ungefähre Sicherheitsbereiche für TikTok, Reels und Shorts und erscheinen nur in der Vorschau.

Im Exportdialog MP4 mit H.264 oder HEVC, 720, 1080 oder 2160 Pixeln an der kurzen Kante und 24, 30 oder 60 Bildern/s wählen. 4K setzt mindestens eine Quelle mit mindestens 2160 Pixeln an der kurzen Kante voraus, 60 fps mindestens eine Quelle mit nominell 59 fps oder mehr. AVAssetReader und AVAssetWriter schreiben das angeforderte Raster mit explizitem Codec und AAC-Ton. Die Editorvorschau spielt unveränderte Einzelclips direkt ab. Bei Schnitten und Formatänderungen nutzt die App native Layer-Instruktionen, bei Farbkorrektur und sichtbaren Ebenen den Core-Image-Compositor. Bei einem Fehler im Reader/Writer-Pfad versucht die App einen Systemexport. Beide Pfade prüfen Abspielbarkeit, Auflösung, Bildrate, Dauer, Codec, erwartetes Tonende, AAC-Decodierung und Videobilder am Anfang, in der Mitte und nahe dem Ende. Diese Laufzeitprüfung misst keine Lautstärke. Stumme Originale bleiben ohne zusätzliche Musik stumm.

- Fotos werden mit PhotosPicker ausgewählt. Die Berechtigung zum Hinzufügen in Fotos wird erst beim Speichern angefragt. Dateien sind über den Systemdialog zugänglich. Die App benötigt kein Mikrofon.
- Die App sendet keine Medien an einen eigenen Server. Im Produktivbetrieb werden für die Kontoverwaltung und Credits unter anderem Projekt-IDs und Dateiprüfsummen übermittelt. Systemdienste können ausgewählte Dateien aus iCloud laden. Gerätebackups und bewusstes Teilen folgen den Systemeinstellungen.
- SwiftData speichert Projektname, Änderungsdatum, ID und den codierten Schnittplan. Kopien liegen unter `Application Support/Studio/<UUID>`. Beim regulären Schließen entfernt die App nicht mehr referenzierte Projektkopien. Das Löschen eines Projekts entfernt seinen Ordner. Originaldateien bleiben erhalten.
- Während Import, Analyse und Export die App geöffnet lassen. Beim Wechsel in den Hintergrund werden laufende Aufgaben zum Abbruch aufgefordert. Ein bereits laufender Dateikopiervorgang kann noch zu Ende laufen. Abgebrochene Exporte werden verworfen. Fertige temporäre Exporte zum Teilen werden beim nächsten App-Start bereinigt, daher vorher sichern.

## Projektstruktur

| Datei | Aufgabe |
| --- | --- |
| App/Studio.swift | Einstieg, Tabs, SwiftData, Photos-Transfer |
| App/Editor.swift | Player, Timeline, Import, Undo und Autosave |
| App/Timeline.swift | Datenmodell, Schnittplanung, Highlights und SRT |
| App/Welcome.swift | Begrüßung und interaktives Tutorial |
| App/Accounts.swift und Server | Schlüsselbund, Invites, Owner, Credit-Verlauf und Backend |
| App/Engine.swift und App/MP4.swift | Medienkopien, Bildkomposition, Audiomix und MP4 |
| App/Analyzer.swift | Audio, Speech, Bildanalyse und Vision |
| App/Panels.swift | Clip-, Ebenen-, Analyse- und Exportdialoge |
| App/Creator.swift | Foundation Models, Teleprompter und Thumbnail |
| App/Assets.xcassets | Eigenes 1024 × 1024 App-Icon |
| Tests | Native XCTest-Integration und synthetischer Testfilm |
| Checks | Plattformunabhängige Swift-Prüfungen und FFmpeg-Kontrolllauf |

## Gerätetest für den Abbruch bei 00:00

1. Auf einem Test-iPhone das Local-Scheme verwenden. Animation beim Kaltstart sowie auf der Startseite beobachten. „Bewegung reduzieren“ deaktiviert die Bewegung. Der iOS-Launchscreen selbst bleibt systembedingt statisch.
2. Dasselbe Kameraoriginal einmal aus Fotos und einmal aus Dateien öffnen. Im Projekt die Werkzeugleiste bis „Diagnose“ wischen. Dauer, Drehung, Codec, Tonspuren und Ausgabegerät prüfen. Bei einem Fehler mit „Kopieren“ den Fehlerbericht sichern und vor Weitergabe auf private Angaben prüfen.
3. Medienlautstärke aufdrehen, Stummodus aktivieren, Original und Schnitt über den Lautsprecher anhören. Anfang, Sprung in die Mitte, Schnitt bei 41 Sekunden, Wiedergabe bis zum Schluss, Undo und erneutes Öffnen prüfen. Zusätzlich mit Frontkamera, Querformat, Hochformat, HEVC/HDR und H.264 wiederholen.
4. Für den automatischen Langtest auf einem dedizierten Testgerät über Xcode eine Kopie des Kameraoriginals in Documents des Testcontainers bereitstellen. Im lokalen Test-Scheme unter Test → Environment Variables `POCKET_CAMERA_FILE` auf dessen Dateinamen setzen. Nur `StudioTests/testDeviceCameraMovie` ausführen. Das Original muss mindestens 80 Sekunden lang sein und hörbaren Ton haben. Der Test prüft Player-Fortschritt, Layer-Bereitschaft, aktivierte Audiospur, sechs 1080p30-Ausgaben mit Audiopegel und Wiedergabe nahe dem Ende. Ohne Gerät oder Dateinamen wird er übersprungen.
5. Optional `POCKET_TEST_PHOTOS=1` für diesen Einzeltest setzen. Er legt sechs Videos in Fotos ab. Die Berechtigung vor Ort erteilen und anschließend alle Ergebnisse in Fotos mit Bild und Ton öffnen. Die Rückmeldung der Fotos-API allein belegt keine hörbare Wiedergabe.

## Testprotokoll

`python3 Checks/long_media.py` mit FFmpeg 7 erzeugt zwei synthetische MOV-Dateien mit 82 Sekunden, 29,97 fps und Prüfton. Die H.264-Quelle hat eine 90°-Displaymatrix. Der HEVC-Clip ist quer. Beide werden mit FFmpeg zu 1080p30 mit AAC gewandelt und vollständig dekodiert. Optional kann ein lokales Kameraoriginal als Pfad übergeben werden. Dieser Kontrolltest führt keinen iOS-Code aus.


**Ausgeführt unter Linux mit Swift 6.1.2.** Die Swift-Dateien wurden syntaktisch geparst. Nur Timeline.swift und der zugehörige Testtreiber wurden kompiliert und ausgeführt. Die Apple-Frameworks konnten hier nicht typgeprüft werden.

```sh
swiftc App/Timeline.swift Checks/main.swift -o /tmp/pocket-check
/tmp/pocket-check
python3 Checks/media.py
```

27 Prüfungen bestanden, darunter Schnitt mit Tempo, Reihenfolge, ungültige Randposition, SRT, JSON-Dateirücklesen, drei Formate, Stille, Wortschutz, Füllwörter, Untertitelsynchronität, Gesichtsfokus, Highlights und Szenengrenzen. Weitere 100 Varianten prüften die Erhaltung der Gesamtdauer und lückenlose Quellgrenzen beim Teilen.

Der Python-Test benötigt ffmpeg, ffprobe und swiftc. Er las den sechssekündigen Testfilm ein, übergab gemessene Pegel an die Swift-Schnittplanung und renderte deren Zeitbereiche 0–2,70 s und 3,86–6 s mit FFmpeg. Alle sechs Ausgaben bei 30 fps mit 1080 × 1920, 1920 × 1080 und 1080 × 1080 Pixeln ließen sich vollständig dekodieren. Videodauer jeweils 4,80 s, H.264 oder HEVC und AAC mit messbarem Ton. Das ist eine unabhängige Kontrolle der Schnittliste. Der Apple-Renderer war an diesem Lauf nicht beteiligt.

Ein mit dem Timeline-Code aus Version 1 geschriebenes Projekt in `Checks/legacy.json` wurde erfolgreich geladen. Die Serverprüfungen liefen mit Node.js 24, SQLite und lokalem Wrangler über HTTPS. Der Cloudflare-Build wurde per Dry Run geprüft. Es wurde kein Server veröffentlicht.

**Native Tests für Ditto.** Das Scheme `PocketStudioTour` enthält den Oberflächentest für das Onboarding im lokalen Modus. Das reguläre Scheme `PocketStudio` enthält den Wiedergabetest und die sechs 1080p-Exportfälle. Für die Fotos-Prüfung in Xcode unter Test → Environment Variables ausdrücklich `POCKET_TEST_PHOTOS=1` setzen und auf einem Testgerät die Berechtigung erteilen. Dieser Test speichert ein echtes Video in der Galerie. Ohne diese Variable wird er übersprungen.

**Noch auszuführen.** Das XCTest-Target prüft mit einer In-Memory-SwiftData-Datenbank sowie einem echten Testfilm Medienkopie, Analyse, Clip-Reihenfolge, SRT, Live-Vorschau, H.264- und HEVC-Export für alle drei Formate, decodiertes Bild und Audiopegel. Diese Tests wurden hier nicht gestartet. Für eine Freigabe sind zusätzlich mindestens folgende manuelle Prüfungen erforderlich.

- Build und Bedienung auf iOS 26, kleine Displays, Liquid Glass, VoiceOver und Haptik.
- Mehrfachauswahl aus Fotos und Dateien, Cloud-Dateien, rotiertes iPhone-Video, HDR, variable Framerate und gemischte Quellen.
- Neustart mit gespeicherten Projekten, wenig Speicherplatz, Hintergrundwechsel, Abbruch, Undo und Projektlöschung.
- Deutsche und englische Aufnahmen mit und ohne Berechtigung, Wortzeiten, Gesichtsausschnitt und Untertitel im gerenderten Bild.
- Lange Podcasts, Wärme und Speicherverbrauch, 4K, 60 fps, HEVC, Bild-Ton-Synchronität, Ausgabe in Fotos und Teilen.
- Apple Intelligence mit verfügbarem und deaktiviertem Modell, Thumbnail-PNG und Teleprompter.

## GitHub Actions für den nativen Exporttest

Der Workflow [Pocket Studio · iOS 26 MP4](.github/workflows/ios-export.yml) ist im Projekt enthalten. Er läuft ausschließlich per `workflow_dispatch`. Pushes, Pull Requests und Zeitpläne starten keinen Build. Zum manuellen Auslösen muss die Workflow-Datei auf dem Standardbranch eines GitHub-Repositories liegen.

Der Job prüft vor der Runner-Zuweisung GitHub.com, öffentliche Sichtbarkeit und den ersten Startversuch. Private und interne Repositories, fehlende Sichtbarkeitsdaten und Wiederholungen eines alten Events werden übersprungen. Diese Einschränkung schützt vor der Nutzung kostenpflichtiger Minuten in privaten Repositories. Ein privates Projekt sollte für einen Test privat bleiben. Es gibt keinen Upload von Artefakten und keinen Actions-Cache. Die Runner-Auswahl ist auf die Standard-Runner `macos-26`, `macos-26-intel`, `macos-15` und `macos-15-intel` begrenzt. GitHub prüft diese Liste vor der Zuweisung. Die Regel kann keine zukünftigen Preisänderungen erkennen. Vor einem manuellen Start die [GitHub-Abrechnung für Actions](https://docs.github.com/en/billing/concepts/product-billing/github-actions) und die Bedingungen des Kontos prüfen. Bei unklaren Kosten keinen Lauf starten.

1. In einem bereits öffentlichen, zugeordneten Repository unter **Actions → Pocket Studio · iOS 26 MP4 → Run workflow** den geprüften Branch und einen Standard-Runner wählen. Bei der Meldung „The job was not acquired by Runner“ hat GitHub keine Maschine zugewiesen. In diesem Fall hilft gegebenenfalls ein Wechsel zwischen ARM und Intel. Für einen erneuten Test einen neuen manuellen Lauf anlegen.
2. `Checks/ci.py` wählt das höchste installierte stabile Xcode 26 und ein verfügbares iPhone mit iOS 26. Fehlt eines davon, schlägt der Job fehl. Die benötigten Simulatoren werden nicht nachinstalliert.
3. `xcodebuild build-for-testing` baut App und XCTest-Target. `test-without-building` führt die Tests aus demselben Build aus. Der native Test ruft den AVFoundation-Exporter der App mit dem Testfilm auf. Er prüft Abspielbarkeit, H.264 und HEVC, Dauer, Auflösung, Bildkontrast an zwei Zeitpunkten und den gemessenen Audiopegel in drei Formaten.
4. `xcresulttool` und der Prüfcode verlangen erfolgreiche Ergebnisse für Projekt-, Vorschau- und Exporttest. Die Werte stehen im Jobprotokoll. Die MP4-Dateien werden im Simulator nach der Prüfung gelöscht. Hardware-Encoding auf einem echten iPhone und Speichern in Fotos bleiben separate Gerätetests.

Lokal geprüft wurden die Workflow-Syntax mit actionlint, die Shell-Syntax, die Auswahllogik und die Auswertung synthetischer Testergebnisse. Es liegt kein nativer Buildnachweis aus GitHub Actions vor.
