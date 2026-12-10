# ThoughtVault-instellingen testen

Serveer deze map lokaal met `python3 -m http.server 48763 --bind 127.0.0.1 --directory docs/mockups/instellingen` en open [het prototype](http://127.0.0.1:48763/). Herlaad de pagina voor elke nieuwe deelnemer. Het prototype gebruikt oefengegevens. Vraag nooit om een eigen sleutel of opname.

Laat vijf collega’s die de huidige instellingen lastig vinden de opdrachten één voor één uitvoeren. Lees alleen de opdracht voor. Noteer of de collega de taak zelfstandig afrondt en waar diegene aarzelt. Geef geen aanwijzingen over de menunamen.

1. Je begint op een lichte laptop en wilt een vergadering kunnen opnemen en uitwerken. Richt ThoughtVault in. Vraag vóór de bevestiging waar de audio en de uitgeschreven tekst naartoe gaan en of gebruik geld kan kosten.
2. Je wilt later terugvinden waar de audio van je volgende opname wordt uitgeschreven. Wijs aan waar dat staat.
3. Je wilt alleen de manier wijzigen waarop de notulen worden gemaakt. Wijs aan hoe je dat doet en controleer daarna of de bestemming van de audio hetzelfde is.
4. Je headset is aangesloten. Zoek waar je de microfoon kunt wijzigen. Geef bij twee deelnemers de variant waarin ze uitvoer naar Obsidian zoeken.

Noteer per deelnemer vier keer geslaagd of vastgelopen, en apart of de deelnemer vóór bevestiging begreep dat de audio het apparaat verlaat. Het criterium is minstens vier van de vijf zelfstandig per opdracht en die laatste uitkomst voor iedereen die online kiest.

## Bestaande instellingen en directe links

| Bestemming | Mac | iPhone en iPad | Windows |
| --- | --- | --- | --- |
| Opnemen | Agenda, detectie van videogesprekken en opnamerechten | Agenda en rechten | Microfoonrechten |
| Uitschrijven en notulen | Verwerking, transcriptie-engine, modellen, providers, sleutels, eigen adressen, prijsgrenzen en gebruik | Verwerking, transcriptie-engine, modellen, providers, sleutels, eigen adressen en prijsgrenzen | Verwerking, transcriptie-engine, modellen, providers, terugval, sleutels, eigen adressen, prijsgrenzen en gebruik |
| Profielen en opmaak | Profielen, Over jou, woordenlijst, huisstijlen | Opnameprofielen, Over jou, woordenlijst, huisstijlen, Mensen | Notulen (standaardprofiel, schrijfstijl en Over jou), woordenlijst, huisstijlen |
| Opslag en koppelingen | iCloud, Obsidian en REST API, Prospect Flow, AI-koppeling (MCP) | iCloud, Obsidian, Prospect Flow | Obsidian, Prospect Flow, AI-koppeling (MCP) |
| App en ondersteuning | Updates waar beschikbaar, over de app, eerste stappen, supportcontact, meldingen en foutrapporten | Over de app, eerste stappen, meldingen en feedback | Algemeen, updates, lokale app, feedback, supportcontact en foutrapporten |

Windows: `/profiles` en `?tab=notulen` gaan naar **Profielen en opmaak**. `?tab=huisstijlen` opent daar **Huisstijlen**. `?tab=obsidian` gaat naar **Opslag en koppelingen → Obsidian**. Mac: bewaar de bestaande debugwaarden voor de oude tabnamen als aliassen. iPhone en iPad: behoud de debuglinks naar profielen en de oude verwerkingroute.

## Verwerkingsadvies meten

Gebruik op elke testmachine dezelfde synthetische Nederlandstalige vergadering. Meet het uitschrijven en de notulen apart. Start de app en lokale dienst opnieuw voor een koude meting. Herhaal met geladen modellen en met een videocall op de achtergrond. Leg per proef het apparaatmodel, de processor, eventuele GPU, geheugen, OS, versies van de app en modellen, tijd per stap, piekgeheugen en eventuele fouten vast. Neem lichte en snellere fysieke Mac- en Windows-laptops op. Gebruik een virtuele machine voor functionele tests.

Verifieer per proef dat de gekozen spraakdienst audio ontvangt en de gekozen notulendienst tekst ontvangt. Gebruik bij de lokale proef een model met lokale gewichten. Een lokaal Ollama-adres kan ook een cloudmodel aanbieden, dus controleer de herkomst van het model. Gebruik voor online proeven uitsluitend de synthetische opname.

| Scenario | Verwachte uitkomst |
| --- | --- |
| Nieuwe installatie | Keuzehulp staat meteen open. Later instellen gaat door zonder providerkeuze. |
| Bestaande combinatie | Het overzicht toont beide bestemmingen. Openen en sluiten verandert geen instellingen. |
| Lichte laptop met lokale modellen | De keuzehulp adviseert beide taken online. |
| Snelle laptop met werkende lokale modellen | De keuzehulp adviseert beide taken lokaal zodra de metingen die combinatie onderbouwen. |
| Ontbrekende of afgewezen sleutel | Herstelactie bij de sleutelcontrole. Bestaande instellingen en sleutel blijven actief. |
| Uitval tijdens een van beide modelcontroles | Herstelactie bij de modelcontrole. Beide bestaande bestemmingen blijven actief. |
| Beide modelcontroles geslaagd | Het bevestigingsscherm toont beide bestemmingen. Pas na opslaan gebruikt een volgende opname de nieuwe combinatie. |
