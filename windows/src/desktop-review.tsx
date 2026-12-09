import FeedbackWidget from "./components/FeedbackWidget";
import { SupportThread } from "./components/support/SupportThread";
import type { SupportTicket } from "./services/supportRelay";
import { useEffect, useState } from "react";
import { IdentityGate } from "./components/support/IdentityGate";
import { useSupportStore } from "./stores/supportStore";
import { RecordingWidget } from "./components/recording/RecordingWidget";
import { OnboardingWizard } from "./components/onboarding/OnboardingWizard";
import { SeedReviewSheet } from "./pages/SeedReviewSheet";
import { usePeopleDirectoryStore } from "./stores/peopleDirectoryStore";
import { useRecordingStore } from "./stores/recordingStore";
import { useTaskHistory } from "./services/taskHistory";
// Development-only fixture, excluded from production Vite entrypoints.
import ReactDOM from "react-dom/client";
import { HashRouter, Routes, Route } from "react-router-dom";
import { Sidebar } from "./components/layout/Sidebar";
import { TitleBar } from "./components/layout/TitleBar";
import { HomePage } from "./pages/HomePage";
import { RecordingPage } from "./pages/RecordingPage";
import { TasksPage } from "./pages/TasksPage";
import { TranscriptsPage } from "./pages/TranscriptsPage";
import { ProfilesPage } from "./pages/ProfilesPage";
import { PeoplePage } from "./pages/PeoplePage";
import { SettingsPage } from "./pages/SettingsPage";
import { useLocalTranscriptsStore } from "./stores/localTranscriptsStore";
import { useSettingsStore } from "./stores/settingsStore";
import "./styles/globals.css";
import "./styles/thoughtvault.css";
const reviewTicket: SupportTicket = { id: "review-a", ref: "TV-2", status: "WAITING_FOR_USER", category: "BUG", description: "De notule is niet gemaakt.", createdAt: "2026-11-10T10:00:00Z", unread: true, lastMessage: { senderRole: "ADMIN", createdAt: "2026-11-10T11:00:00Z", excerpt: "Wil je het nog een keer proberen?" } };
const reviewTickets: SupportTicket[] = [reviewTicket, { id: "review-b", ref: "TV-1", status: "RESOLVED", category: "QUESTION", description: "Hoe pas ik mijn profiel aan?", createdAt: "2026-11-09T10:00:00Z", unread: false, lastMessage: null }];
const reviewMessages = [ { id: "review-1", body: "De notule is niet gemaakt.", senderRole: "USER", createdAt: "2026-11-10T10:00:00Z" }, { id: "review-2", body: "Wil je het nog een keer proberen?", senderRole: "ADMIN", createdAt: "2026-11-10T11:00:00Z" } ];
const reviewStores = new Map<number, Map<string, unknown>>();
let reviewCorrections: unknown = {version:2,dismissed:[],entries:[
 {id:"review-yinga",canonical:"Yinga",variants:["Jengo"],learned:["Jinga","Django"],scope:null,enabled:true,note:"Merknaam van de klant"},
 {id:"review-prezent",canonical:"Prezent",variants:[],scope:null,enabled:false}]};
const reviewContextFiles = new Map<string, string>();
// ?scenario=cloud-stt-openrouter: an OpenRouter key whose workspace allows the transcription models of 25 November 2026.
const cloudSttOpenRouter = new URLSearchParams(location.search).get("scenario") === "cloud-stt-openrouter";
if (cloudSttOpenRouter) useSettingsStore.setState({transcription_engine:"cloud_api",cloud_stt_provider:"openrouter",cloud_stt_model:"microsoft/mai-transcribe-2"});
// ?scenario=handleiding: sample data for the manual screenshots (scripts/handleiding-shots-windows.sh).
const handleiding = new URLSearchParams(location.search).get("scenario") === "handleiding";
// The wizard reads root-level theme variables; the app sets this in App.tsx.
if (location.hash.startsWith("#/onboarding")) document.documentElement.dataset.theme = "dark";
const handleidingReplies: Record<string, unknown> = handleiding ? {
 get_audio_devices: [{id:"mic",name:"Microfoon (Realtek Audio)",is_default:true,is_input:true}],
 get_system_specs: {cpu:"Intel Core i7-1355U",architecture:"x86_64",memory_gb:16,threads:12,os_version:"Windows 11 Pro",free_storage_gb:212},
 whisper_model_status: {exists:true,path:"",size_bytes:1_500_000_000}, get_app_version: "1.0.320", "plugin:app|version": "1.0.320",
} : {};
// Saved recordings for the "Opgeslagen opnames" dialog; one has a finished notule.
const reviewRecordingsDir = "C:\\Users\\Review\\ThoughtVault\\Recordings";
const reviewRecordings = [
  "combined_1796723191.wav", "combined_1796641996.wav", "import_1796209338_testopname-TV-000026.wav", "combined_1796207316.wav",
  "combined_1796119194.wav", "combined_1796034908.wav", "recording_1796033125.wav", "system_audio_20261130-110525-e632ad88.wav",
  "import_1794926517_bron-3.wav", "import_1794926490_bron-2.wav", "import_1794926460_bron-1.wav", "combined_1794913307.wav",
  "combined_1794909028.wav", "import_1794479760_WhatsApp Audio 2026-11-12 at 10.21.19.wav", "combined_1794398700.wav",
  "combined_1794386946.wav", "combined_1794312568.wav", "combined_1794317784.wav", "combined_1794302937.wav",
  "recording_1794224463.wav", "combined_1794224444.wav",
].map((filename, index) => ({ path: `${reviewRecordingsDir}\\${filename}`, filename, size_bytes: 1_600_000 + index * 2_100_000,
  created_at: Number(/_(\d{10})/.exec(filename)?.[1] ?? 1796034325) , duration_seconds: 120 + index * 47 }));
useTaskHistory.setState({ entries: [{ id: "review-saved", title: "AI inzetten voor offertes en werkverlichting", created_at: "2026-11-10T13:39:31Z",
  status: "completed", audio_path: `${reviewRecordingsDir}\\combined_1794312568.wav`, transcript_id: "review-saved", steps: [] }, ...useTaskHistory.getState().entries] });
Object.assign(window, { __TAURI_INTERNALS__: {
 metadata: {currentWindow:{label:"main"},currentWebview:{label:"main"}}, transformCallback: () => 0,
 invoke: async (command: string, args?: {document?:unknown;path?:string;rid?:number;key?:string;value?:unknown;name?:string;contents?:string;request?:{url:string;method:string;body?:string}}) => {
  // Fixtures run before credential or proxy fallbacks; no support request leaves this page.
  if (command in handleidingReplies) return handleidingReplies[command];
  if (command === "load_credential") return "r".repeat(43);
  if (command === "store_credential" || command === "log_write") return;
  if (command === "log_tail") return "";
  if (command === "get_app_version") return "review";
  if (command === "get_system_specs") return { cpu: "Review PC", memory_gb: 16, os_version: "Windows review" };
  if (command === "proxy_request") {
    const request = args?.request;
    if (handleiding && request?.url === "https://openrouter.ai/api/v1/key") return { status: 200, body: "{}" };
    if (cloudSttOpenRouter && request?.url.startsWith("https://openrouter.ai/api/v1/models/user")) return { status: 200, body: JSON.stringify({ data: [
      ["openai/gpt-4o-transcribe", "OpenAI: GPT-4o Transcribe"], ["openai/gpt-4o-mini-transcribe", "OpenAI: GPT-4o Mini Transcribe"],
      ["openai/whisper-large-v3-turbo", "OpenAI: Whisper Large V3 Turbo"], ["openai/whisper-large-v3", "OpenAI: Whisper Large V3"],
      ["nvidia/nemotron-3.5-transcribe", "NVIDIA: Nemotron 3.5 Transcribe"], ["mistralai/voxtral-small-transcribe-3-0", "Mistral: Voxtral Small Transcribe 3"],
      ["mistralai/voxtral-mini-transcribe-3-0", "Mistral: Voxtral Mini Transcribe 3"], ["meta/muse-voice-transcribe-1.0", "Meta: Muse Voice Transcribe 1.0"],
      ["google/gemini-3.5-transcribe", "Google: Gemini 3.5 Transcribe"], ["elevenlabs/scribe-v2", "ElevenLabs: Scribe v2"],
      ["microsoft/mai-transcribe-2", "Microsoft: MAI-Transcribe 2"], ["x-ai/grok-stt-2.0", "SpaceXSI: Grok STT 2.0"],
      ["assemblyai/universal-3-6-pro", "AssemblyAI: Universal-3.6 Pro"], ["fish-audio/transcribe-1-pro", "Fish Audio: Transcribe 1 Pro"],
    ].map(([id, name]) => ({ id, name, architecture: { output_modalities: ["transcription"] } })) }) };
    if (!request || !request.url.startsWith("https://thoughtvault.yinga.ai/support/")) throw new Error("Review fixture blocks proxy access");
    const path = new URL(request.url).pathname.replace("/support", "");
    const response = (data: unknown) => ({ status: 200, body: JSON.stringify(data) });
    if (path === "/installations") return response({});
    if (path === "/tickets") return response({ data: reviewTickets, pagination: {} });
    if (path === "/unread-count") return response({ data: { count: 1 } });
    if (/^\/tickets\/review-[ab]\/messages$/.test(path)) {
      if (request.method === "POST") return response({ id: "review-reply", body: JSON.parse(request.body ?? "{}").body, senderRole: "USER", createdAt: new Date().toISOString() });
      return response({ data: reviewMessages });
    }
    if (path === "/reports") return response({ ticketId: "review-a", ref: "TV-2", repeated: false, count: 1, logAttached: false });
    throw new Error("Review fixture has no matching support response");
  }
  if (command === "get_recordings_dir") return reviewRecordingsDir;
  if (command === "list_recordings") return reviewRecordings;
  if (command === "read_context_file") return reviewContextFiles.get(args!.name!) ?? null;
  if (command === "write_context_file") { reviewContextFiles.set(args!.name!, args!.contents!); return; }
  if (command === "plugin:store|load") {
    const rid = reviewStores.size + 1;
    reviewStores.set(rid, new Map(args?.path === "local-transcripts.json" ? [["items",useLocalTranscriptsStore.getState().items]] : []));
    return rid;
  }
  if (command === "plugin:store|get") { const store = reviewStores.get(args!.rid!); return [store?.get(args!.key!),store?.has(args!.key!) ?? false]; }
  if (command === "plugin:store|set") { reviewStores.get(args!.rid!)?.set(args!.key!,args!.value); return; }
  return command === "load_personal_corrections" ? reviewCorrections : command === "save_personal_corrections" ? (reviewCorrections = args?.document) : command === "plugin:app|name" ? "ThoughtVault" : command === "get_system_info" ? {cpu_name:"Review PC",ram_gb:16,cpu_cores:8} : [];
 },
}, __TAURI_EVENT_PLUGIN_INTERNALS__: {unregisterListener: () => {}} });
window.fetch = async () => { throw new Error("Review fixture blocks network access"); };
useSupportStore.setState({ installation_id: "11111111-1111-4111-8111-111111111111", name: "Review", email: "fake@example.com", unread_count: 1, queue: [] });
useSettingsStore.setState({has_completed_onboarding:true});
useLocalTranscriptsStore.setState({items:Array.from({length:8}, (_, i) => ({id:`local-review-${i}`,title:["Projectoverleg","Idee voor volgende week","Voorbereiding klantgesprek"][i%3],duration_seconds:180,tags:[],created_at:new Date().toISOString(),updated_at:new Date().toISOString(),raw_transcription:"Jengo bespreekt de planning.",notule_html:"<h2>Besproken</h2><p>Jengo bespreekt de planning.</p>"}))});
usePeopleDirectoryStore.setState({people: [usePeopleDirectoryStore.getState().createDefaultPerson({name:"Voorbeeld persoon",role:"Projectleider",organization:"Voorbeeldteam",responsibilities:["Planning bewaken"]})]});
// Suggestions on the first local notule: a term, a new person and a remainder for the directory person.
reviewContextFiles.set("context-suggestions.json", JSON.stringify({"local-review-0": {
 terms:[{heard:"Kuber netes",canonical:"Kubernetes",note:"Platform voor containerbeheer"}],
 people:[{name:"Sanne Bakker",role:"Projectleider",organization:"Gemeente Utrecht",responsibilities:["Planning","Subsidieaanvraag"],topics:["Subsidie"],heardAs:["Sanne Backer"],candidateIds:[]},
  {name:"Voorbeeld persoon",role:"Teamleider",organization:"",responsibilities:[],topics:[],heardAs:["Voorbeeld P."],matchedPersonId:usePeopleDirectoryStore.getState().people[0].id,candidateIds:[]}]}}));
if (handleiding) {
 // Relative to now, so the list keeps its "Vandaag" and "Gisteren" groups whenever the shots are retaken.
 const at = (daysAgo: number, hoursAgo: number) => new Date(Date.now() - (daysAgo * 24 + hoursAgo) * 3_600_000).toISOString();
 const note = (i: number, title: string, daysAgo: number, hoursAgo: number, minutes: number, tags: string[], summary: string, body: string) => ({id:`local-handleiding-${i}`,title,duration_seconds:minutes*60,tags,created_at:at(daysAgo,hoursAgo),updated_at:at(daysAgo,hoursAgo),profile_id:"standaard",profile_name:"Standaard",has_notes:true,has_transcription:true,raw_transcription:summary,preview:summary,notule_html:`<p>${summary}</p>${body}`});
 useSupportStore.setState({name:"Sanne Bakker",email:"sanne@example.com"});
 useLocalTranscriptsStore.setState({items:[
  note(0,"Schadebezoek Keizersgracht",0,1,42,["schade","klant"],"Bezoek aan het pand na de waterschade van vorige week. De oorzaak ligt bij een lekkende afvoer op de tweede verdieping.","<h2>Besproken</h2><ul><li>De vloer in de keuken is over ongeveer twaalf vierkante meter aangetast.</li><li>De bewoner heeft foto's van voor en na de lekkage aangeleverd.</li><li>Een contra-expertise is nodig voordat het herstel start.</li></ul><h2>Besluiten</h2><ul><li>Het rapport gaat uiterlijk vrijdag naar de verzekeraar.</li><li>Het herstel wacht op de uitkomst van de contra-expertise.</li></ul><h2>Actiepunten</h2><table><thead><tr><th>Wat</th><th>Wie</th><th>Wanneer</th></tr></thead><tbody><tr><td>Rapport opstellen</td><td>Jan de Vries</td><td>Vrijdag</td></tr><tr><td>Contra-expertise inplannen</td><td>Jan Smit</td><td>Volgende week</td></tr><tr><td>Offerte vloerherstel opvragen</td><td>Pieter Bos</td><td>Dinsdag</td></tr></tbody></table>"),
  note(1,"Weekstart team Schade",0,3,25,["team"],"Planning van de week doorgenomen. Drie nieuwe dossiers verdeeld en de achterstand op rapportages besproken.","<h2>Besproken</h2><ul><li>Drie nieuwe dossiers zijn verdeeld.</li></ul>"),
  note(2,"Kennismaking aannemer Bos Bouw",1,0,31,["leverancier"],"Eerste gesprek over samenwerking bij vloerherstel. Afspraken gemaakt over doorlooptijd en offertes.","<h2>Besproken</h2><ul><li>Doorlooptijd van offertes: vijf werkdagen.</li></ul>"),
  note(3,"Idee: checklist voor schadebezoeken",2,1,4,["idee"],"Losse gedachte na het bezoek van dinsdag: een vaste checklist voorkomt dat foto's of meterstanden ontbreken.","<h2>Idee</h2><p>Een vaste checklist per type schade.</p>"),
  note(4,"Kwartaaloverleg klantenservice",6,2,58,["klant","team"],"Cijfers van het derde kwartaal besproken. De wachttijd aan de telefoon is gedaald, de afhandeltijd per dossier nog niet.","<h2>Besproken</h2><ul><li>Wachttijd gedaald.</li></ul>"),
  note(5,"Voorbereiding jaargesprek",12,0,18,[],"Punten verzameld voor het jaargesprek: opleiding, verdeling van dossiers en thuiswerkdagen.","<h2>Punten</h2><ul><li>Opleiding.</li></ul>"),
 ]});
 const person = usePeopleDirectoryStore.getState().createDefaultPerson;
 usePeopleDirectoryStore.setState({people:[
  person({name:"Jan de Vries",role:"Schade-expert",organization:"Achmea",aliases:["Jan V."],meetingTypes:["Schadebezoek"],expertiseTags:["Waterschade","Funderingsherstel"],responsibilities:["Rapport opstellen","Contra-expertise plannen"],emails:["jan.devries@example.com"],isInternal:false}),
  person({name:"Jan Smit",role:"Projectleider",organization:"Gemeente Utrecht",responsibilities:["Planning bewaken"],emails:["jan.smit@example.com"],isInternal:false}),
  person({name:"Pieter Bos",role:"Teamleider",organization:"ThoughtVault",meetingTypes:["Weekstart"],responsibilities:["Offertes beoordelen"],emails:["pieter.bos@example.com"],isInternal:true}),
  person({name:"Fatima El Amrani",role:"Klantadviseur",organization:"ThoughtVault",expertiseTags:["Zakelijke polis"],emails:["fatima.elamrani@example.com"],isInternal:true}),
 ]});
 useRecordingStore.setState({backgroundTasks:[
  {task_id:"handleiding-1",status:"transcribing",progress:38,filename:"recording_1794562320.wav",mode:"combined",duration_seconds:1860,created_at:new Date(Date.now()-4*60_000).toISOString()},
 ]});
 // Finished tasks for Geschiedenis: one with a notule, one failed, one cancelled.
 const done = (id: string, title: string, hoursAgo: number, status: "completed" | "failed" | "cancelled", steps: [string, number][], extra = {}) => {
  let t = Date.now() - hoursAgo * 3_600_000;
  const created = new Date(t).toISOString();
  const spans = steps.map(([label, seconds]) => { const step = {label, started_at:new Date(t).toISOString(), finished_at:new Date(t + seconds * 1000).toISOString()}; t += seconds * 1000; return step; });
  return {id, title, transcript_id:id, filename:`${id}.wav`, profile_id:"standaard", profile_name:"Standaard", mode:"combined" as const, created_at:created,
   finished_at:new Date(t).toISOString(), status, recording_seconds:1500, audio_path:`C:\\Opnames\\${id}.wav`, transcription_engine:"Whisper · medium",
   notule_provider:"OpenAI", notule_model:"gpt-5.6-terra", steps:spans, ...extra};
 };
 useTaskHistory.setState({entries:[
  done("local-handleiding-1","Weekstart team Schade",3,"completed",[["Transcriberen",210],["Concept schrijven",95],["Inhoudscontrole",48]]),
  done("local-handleiding-7","Overleg planning vloerherstel",26,"failed",[["Transcriberen",180],["Concept schrijven",30]],{error_message:"API-limiet bereikt (429), ook na een nieuwe poging."}),
  done("local-handleiding-8","Klantgesprek Bouwbedrijf Noord",50,"cancelled",[["Transcriberen",95]],{recording_deleted:true}),
 ]});
 Object.assign(reviewTicket, {description:"Opnemen stopt onverwacht na een paar minuten.",lastMessage:{senderRole:"ADMIN",createdAt:"2026-11-10T11:00:00Z",excerpt:"Welke microfoon gebruik je?"}});
 reviewTickets[1].description = "Waar vind ik mijn notulen terug?";
 reviewMessages[0].body = reviewTicket.description;
 reviewMessages[1].body = "Dank voor je melding. Welke microfoon gebruik je, en gebeurt het ook bij een opname van alleen de microfoon?";
}
if (new URLSearchParams(location.search).get("scenario") === "cloud-stt") useSettingsStore.setState({transcription_engine:"cloud_api",cloud_stt_provider:"groq",cloud_stt_model:"whisper-large-v3-turbo"});
if (new URLSearchParams(location.search).get("scenario") === "recording") useRecordingStore.setState({phase:"recording",recordingStartedAt:Date.now()});
function IdentityReview() {
 const [ready, setReady] = useState(false);
 useEffect(() => { useSupportStore.setState({ name: "", email: "" }); setReady(true); }, []);
 return <div className="app-shell" data-theme="dark"><TitleBar/>{ready && <IdentityGate/>}</div>;
}
const pages = {"/support":<FeedbackWidget initialOpen/>,"/support-thread":<SupportThread ticket={reviewTicket} onBack={() => history.back()}/>,"/seed-review":<SeedReviewSheet candidates={["voorbeeld@example.test"]} onClose={() => history.back()}/>,"/":<HomePage/>,"/recording":<RecordingPage/>,"/tasks":<TasksPage/>,"/transcripts":<TranscriptsPage/>,"/profiles":<ProfilesPage/>,"/people":<PeoplePage/>,"/settings":<SettingsPage/>};
if (new URLSearchParams(location.search).get("scenario") === "widget") {
 void import("./styles/widget.css").then(() => { const root = document.getElementById("root")!; root.id = "widget-root"; ReactDOM.createRoot(root).render(<RecordingWidget/>); });
} else ReactDOM.createRoot(document.getElementById("root")!).render(<HashRouter><Routes><Route path="/identity" element={<IdentityReview/>}/><Route path="/onboarding" element={<div className="app-shell" data-theme="dark"><OnboardingWizard/></div>}/><Route path="/*" element={<div className="app-shell" data-theme="dark"><TitleBar/><div style={{flex:1,display:"flex",minHeight:0}}><Sidebar/><main className="app-main"><div className="app-main-content"><Routes>{Object.entries(pages).map(([path,element]) => <Route key={path} path={path} element={element}/>)}</Routes></div></main></div></div>}/></Routes></HashRouter>);
