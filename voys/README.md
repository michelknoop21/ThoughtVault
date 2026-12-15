# Voys Webphone in ThoughtVault

Deze versie is voor lokale verificatie. Chrome Web Store heeft een concept met de ID `cmoomemicldofnahdgakaegfldgapiik`. De Edge-registratie staat open. Test met een afgescheiden Voys-account en twee testtoestellen. Gebruik geen klantgesprekken.

## Werking

De MV3-extensie draait alleen op https://webphone.voys.nl/. De detector volgt de teller in `c-session-count` en de klasse van `c-sessions c-session`. Alleen één actieve sessie kan een opnamevoorstel starten. De Voys-sessie-ID blijft in de tab. De extensie leest geen contactgegevens, audio of inloggegevens. Ze verzendt via native messaging de browsernaam, de status en bij een gesprek een willekeurige UUID. Het laatste bericht per browser staat lokaal in de gegevensmap van de app en vervalt na 2,5 seconden. Het laatste bestand kan na afsluiten blijven staan.

De opname begint na bevestiging. Meerdere sessies, een andere gesprekspartner tijdens doorverbinden of een ontbrekend gespreksscherm pauzeren de opname. Alleen de oorspronkelijke sessie kan automatisch hervatten. Bij ophangen, uitschakelen, conflicterende browsers of verlopen status stopt ThoughtVault de eigen opname. Bij gewijzigde Voys-markup of een vertraagd statusbericht kan de grens van een privégesprek afwijken. Controleer dit met herkenbare testzinnen en de opgenomen audio. Het geluidsbereik is dat van de bestaande gecombineerde opname, inclusief ander systeemgeluid.

## Installatie voor verificatie

- Voer `node --test voys/status.test.mjs` uit vanuit de projectmap. Laad `voys/extension` als uitgepakte extensie in een schoon testprofiel. De publieke Chrome Web Store-sleutel geeft de uitgepakte extensie hetzelfde ID als het Chrome-concept.
- macOS gebruikt de gesandboxte app in /Applications. Maak de registratie voor beide browsers met `TMPDIR="$PWD" voys/build-mac-host.sh "$PWD/voys.pkg"` op de SSD. Het losse testpakket is niet ondertekend. Neem de registraties bij release op in de ondertekende installatie. Een losse app uit de DMG installeert deze bestanden niet.
- Windows registreert bij inschakelen de host voor gevonden browsers onder HKCU. Controleer met een geïnstalleerde Windows-build. De lokale Rust-tests op macOS testen de registeraanpassing niet.
- Schakel Gespreksdetectie in bij Opnemen op de Mac of Algemeen op Windows. Open Voys Webphone en controleer de verbinding. Controleer de microfoon en de toestemming voor systeemaudio bij de eerste testopname.

## Voor publicatie

Registreer dezelfde extensie in beide winkels. Laat de publieke sleutel uit het uploadpakket. Voeg de door Edge toegewezen ID toe bij `VoysHost.stores`, `STORES` en de toegestane extensieherkomsten in het Mac-pakket. Controleer de installatieknoppen in beide browsers. Zie [Chrome native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging) en [Edge native messaging](https://learn.microsoft.com/en-us/microsoft-edge/extensions/developer-guide/native-messaging).

Controleer op een schone Mac en Windows-pc per browser de installatie, app- en browserherstart, verbroken verbinding, geweigerde audiorechten, inkomend en uitgaand bellen, gemiste oproep, negeren, handmatig pauzeren, wachtstand, warme en koude overdracht, afgebroken overdracht en ophangen. Vergelijk beide geluidskanalen en de uitwerking met de testzinnen. Privéoverleg mag in geen van beide voorkomen. Controleer dat een handmatige opname ongewijzigd doorloopt en dat Klantgesprek alleen voor de goedgekeurde opname geldt.
