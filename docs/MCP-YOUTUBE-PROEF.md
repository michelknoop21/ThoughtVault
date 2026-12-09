# YouTube naar ThoughtVault

Start ThoughtVault, zet **AI-koppeling** en **Wijzigingen toestaan** aan en stel je OpenRouter-sleutel in ThoughtVault in. Gebruik de gewone ThoughtVault-MCP-configuratie uit [AI-koppeling](MCP.md). De client vraagt alleen om de videolink; ThoughtVault voert de OpenRouter-aanroep uit en houdt de sleutel zelf.

Start Codex of Claude Code vanuit deze checkout. Gebruik in Codex `$thoughtvault-youtube` en in Claude Code `/thoughtvault-youtube`, gevolgd door de link. Je kunt ook gewoon vragen: “Vat deze YouTube-video samen met tijdcodes: [link].”

De tool accepteert één publieke video via een reguliere, korte, Shorts-, live- of embedlink. Hij geeft een concepttranscript in de gesproken taal en een Nederlandse samenvatting met tijdcodes. Deze verwerking gebruikt OpenRouter-tegoed. Als de provider de video niet kan openen of de uitvoer afbreekt, geeft de tool een fout. Lange video’s kunnen de limiet bereiken. Controleer het concept aan de hand van de bron.

Zeg “bewaar het in ThoughtVault” als je een notitie met de bronlink, samenvatting en transcriptie wilt. De MCP geeft het notitie-ID terug. Zet bij een proef `save: false` om alleen de voorvertoning op te vragen.
