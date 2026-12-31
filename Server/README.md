# Kontoserver für Pocket Studio

## Zwei getrennte Betriebsarten

Der ausgelieferte Quellstand ist ein **lokaler Testbuild für Joel und Ditto**. Er öffnet ohne Server das Studio, weist auf den Testbetrieb hin und verbucht keine Credits. Er enthält weder eine Owner-Rolle noch eine Funktion zum Umschalten des Betriebsmodus in der Oberfläche. Jeder mit dieser Test-IPA kann lokal schneiden. Sie ist nicht für die Verteilung als zugangsbeschränkte Produktivversion geeignet.

Für den Produktivbuild sind zwei Konstanten in [App/Accounts.swift](../App/Accounts.swift) zu ändern. Setze `Service.localTest` auf `false` und `Service.origin` auf die vollständige HTTPS-Origin deines Workers ohne Pfad. Fehlt die Adresse oder ist sie ungültig, bleibt der Zugang geschlossen. Ein anderer Server braucht einen neuen Build. Die Adresse darf öffentlich sein. Geheimnisse gehören ausschließlich auf den Server. Der Testmodus erzeugt keine Rechte oder Guthaben auf dem Server.

## Kostenlose Bereitstellung durch Joel

Verwende ein eigenes, mit Mehrfaktor-Authentifizierung geschütztes Cloudflare-Konto und **Workers Free**. Die verwendeten SQLite Durable Objects sind im [Free-Tarif](https://developers.cloudflare.com/durable-objects/platform/pricing/) verfügbar. Im Free-Tarif führen überschrittene Grenzen zu Fehlern. Kein Upgrade, keine bezahlten Zusatzdienste und keine kostenpflichtige Domain sind erforderlich. Verwende die enthaltene workers.dev-Adresse. Wenn Cloudflare eine kostenpflichtige Option verlangt, brich ab. Die folgende Einrichtung ist für Node.js 24 und ein privates Terminal mit Bash gedacht.

1. Im Repository in den Ordner `Server` wechseln. Der Worker-Name in `wrangler.jsonc` kann vor der ersten Bereitstellung angepasst werden. Die Bindung STUDIO und den Klassennamen danach beibehalten, damit die SQLite-Daten erhalten bleiben.
2. Tests starten und im eigenen Cloudflare-Konto anmelden.

```bash
cd Server
node --test test.mjs
npx wrangler@4 login
npx wrangler@4 whoami
npx wrangler@4 deploy --dry-run
npx wrangler@4 deploy
```

3. Die ausgegebene HTTPS-Adresse prüfen. Ohne SETUP_SECRET ist die erstmalige Einrichtung gesperrt. Die Adresse wie oben in der App konfigurieren und die produktive Version von Ditto bauen lassen. Auf dem iPhone eine Gerätesperre einrichten. Signulous muss den Schlüsselbundzugriff der signierten App zulassen. Einen Wechsel der Bundle-ID, des Signierteams oder der Keychain-Gruppe vermeiden.
4. Erst wenn die **Produktiv-App** auf Joels iPhone geöffnet ist, in einem privaten Terminal ohne Aufzeichnung die folgenden Befehle ausführen. Die URL wird interaktiv abgefragt. Ausschließlich die eigene, von Wrangler ausgegebene Adresse verwenden.

```bash
set +x
read -r -p "Eigene HTTPS-Origin des Workers: " STUDIO_ORIGIN
export SETUP_SECRET="$(openssl rand -hex 32)"
printf '%s' "$SETUP_SECRET" | npx wrangler@4 secret put SETUP_SECRET
node activate.mjs "$STUDIO_ORIGIN"
```

5. Der Server erzeugt den einmalig gültigen Owner-Code und gibt ihn nur an das authentifizierte Terminal zurück. Innerhalb von zehn Minuten auf Joels Gerät einlösen. Der Zugang benötigt keine Einladung. Den Code nicht in GitHub, Chat, CI, Screenshots oder an Ditto weitergeben. Vor der ersten Aktivierung ersetzt ein erneuter Aufruf von `activate.mjs` einen ungenutzten Code.
6. Im Profil **Owner-Dashboard** und das unbegrenzte Guthaben kontrollieren. Danach das Einrichtungsgeheimnis entfernen und den Terminalverlauf einschließlich Scrollback schützen.

```bash
npx wrangler@4 secret delete SETUP_SECRET
unset SETUP_SECRET STUDIO_ORIGIN
```

Es kann nur einen Owner geben. Die Rolle ist an den Besitz des privaten Aktivierungscodes und anschließend an die Sitzung im Schlüsselbund gebunden. Die App überprüft keinen bürgerlichen Namen. Auch wer den Cloudflare-Account kontrolliert, kann den Servercode ändern. Deshalb ausschließlich Joel Zugriff auf die Serververwaltung erteilen. Für die spätere Entsperrung des Owner-Tokens verlangt iOS Benutzerpräsenz, etwa Face ID oder Gerätecode. Beim Hintergrundwechsel verwirft die App die Owner-Sitzung im Arbeitsspeicher.

## Betrieb und Grenzen

* Der Server akzeptiert JSON über HTTPS. Die App folgt keinen HTTP-Weiterleitungen. Die Sitzung wird als Bearer-Token übermittelt. Nur Prüfsummen von Codes und Sitzungstokens stehen in SQLite. Neue Authentifizierungen benötigen eine Verbindung zum Server. Beim Zurückkehren in die App wird die Sitzung erneut geprüft. Bei einem Ausfall können bereits geöffnete lokale Bearbeitungen fortgesetzt werden. Geschützte Serveroperationen müssen online bestätigt werden.
* Einladungen im Owner-Dashboard haben keine feste Gesamtzahl. Pro Anfrage wird ein Code erzeugt, der einmal sichtbar und sieben Tage gültig ist. Ein Widerruf sperrt den Code und gegebenenfalls den bereits aktivierten Zugang beim nächsten Serverkontakt. Lokale Filme werden nicht gelöscht. Es gibt 50 Einträge pro Seite und eine Begrenzung auf 90 Anfragen pro IP und Minute.
* Sitzungen laufen nach 90 Tagen Inaktivität ab. Schlüsselbunddaten werden nicht auf andere Geräte übertragen. Bei Geräteverlust, abgelaufener Sitzung oder fehlendem Zugriff auf den Schlüsselbund gibt es keine automatische Wiederherstellung. Ein neuer Invite erstellt ein neues Nutzerkonto. Die erneute Einrichtung eines bestehenden Owners erfordert einen kontrollierten administrativen Eingriff in die eigene Serverinstanz. Keinesfalls das Durable Object löschen. Vor dem produktiven Einsatz Wiederherstellung und Sicherung planen.
* Ein erfolgreicher manueller Export bringt einen Credit, sofern das Quellmaterial bisher unvergütet ist. Das gilt auch bei geänderten Exportparametern oder einer neuen Projekt-ID nur einmal je Konto und Quellmaterial. Eine unveränderte Teilung, bloßer Import, alte Projekte ohne Herkunftsnachweis und das Tutorial sind ausgeschlossen. Zehn vergütete Exporte pro Konto in 24 Stunden sind das Maximum. Videos, Audiodaten und Transkripte bleiben auf dem Gerät. Die App übermittelt Projekt-ID, Dateiprüfsummen, Dauer, Bearbeitungsmerkmale und Aktionsnamen.
* Schnitt, Shorts, Untertitel und KI-Text kosten je einen Credit pro erfolgreicher Anfrage. Ein kompletter Satz Vorschläge zählt als eine Anfrage. Die Reservierung wird vor der lokalen Verarbeitung vorgenommen und bei Erfolg bestätigt. Abbrüche geben die Reservierung frei, verwaiste Reservierungen laufen nach zwei Stunden aus. Ein erfolgreich berechneter KI-Videovorschlag schließt das betreffende Projekt von der Prämie aus, auch wenn er verworfen wird. Lokale Schreibvorlagen ohne KI sind kostenlos.
* Die Buchung erfolgt mit SQLite-Transaktionen und eindeutigen Ereignissen. Der Server sperrt bereits bekannte Quell- und Ausgabedateien, bucht Reservierungen maximal einmal und akzeptiert keine vom Client bestimmten Beträge oder Rollen. Die Prämie setzt Meldungen der App voraus. Ohne unabhängige Attestierung kann ein veränderter Client neue Prüfsummen oder Projektdaten vortäuschen. Lokale KI in einer selbst veränderten IPA kann der Server nicht erzwingen. Es gibt keine Garantie gegen manipulierte Clients oder neu codierte Kopien. Für wirtschaftlich verwertbare Credits ist ein zusätzlicher vertrauenswürdiger Nachweis erforderlich.
* Die Anwendung ist für eine persönliche Beta ausgelegt. Der einzelne Durable Object serialisiert Kontovorgänge. Infrastrukturgrenzen gelten auch für den Owner. Kein bezahlter Dienst, kein Zahlungsverkehr und keine Übertragung von Medien an Cloudflare sind eingerichtet.

## Prüfschritte

`node --test test.mjs` nutzt SQLite im Arbeitsspeicher. Geprüft werden unter anderem Rollen, einmalige Aktivierung, parallele Einlösung, Widerruf, reservierte Credits, Wiederholungen und Ausschluss von KI-Projekten. Für eine getrennte lokale Worker-Instanz kann `npx wrangler@4 dev --local --local-protocol https` verwendet werden. Keine Produktivschlüssel dafür verwenden.
