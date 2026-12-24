/** Airlines by the two characters their flight numbers start with: the three letters flight trackers use, the name, and their own site, where you check in. */
const AIRLINES: Record<string, [icao: string, name: string, site: string]> = {
  AA: ["AAL", "American", "https://www.aa.com/"],
  UA: ["UAL", "United", "https://www.united.com/"],
  DL: ["DAL", "Delta", "https://www.delta.com/"],
  WN: ["SWA", "Southwest", "https://www.southwest.com/air/check-in/"],
  B6: ["JBU", "JetBlue", "https://www.jetblue.com/"],
  AS: ["ASA", "Alaska", "https://www.alaskaair.com/"],
  HA: ["HAL", "Hawaiian", "https://www.hawaiianairlines.com/"],
  NK: ["NKS", "Spirit", "https://www.spirit.com/"],
  F9: ["FFT", "Frontier", "https://www.flyfrontier.com/"],
  G4: ["AAY", "Allegiant", "https://www.allegiantair.com/"],
  SY: ["SCX", "Sun Country", "https://suncountry.com/"],
  MX: ["MXY", "Breeze", "https://www.flybreeze.com/"],
  AC: ["ACA", "Air Canada", "https://www.aircanada.com/"],
  WS: ["WJA", "WestJet", "https://www.westjet.com/"],
  AM: ["AMX", "Aeromexico", "https://www.aeromexico.com/"],
  Y4: ["VOI", "Volaris", "https://www.volaris.com/"],
  CM: ["CMP", "Copa", "https://www.copaair.com/"],
  AV: ["AVA", "Avianca", "https://www.avianca.com/"],
  LA: ["LAN", "LATAM", "https://www.latamairlines.com/"],
  BA: ["BAW", "British Airways", "https://www.britishairways.com/"],
  VS: ["VIR", "Virgin Atlantic", "https://www.virginatlantic.com/"],
  EI: ["EIN", "Aer Lingus", "https://www.aerlingus.com/"],
  AF: ["AFR", "Air France", "https://www.airfrance.com/"],
  KL: ["KLM", "KLM", "https://www.klm.com/"],
  LH: ["DLH", "Lufthansa", "https://www.lufthansa.com/"],
  LX: ["SWR", "Swiss", "https://www.swiss.com/"],
  OS: ["AUA", "Austrian", "https://www.austrian.com/"],
  SN: ["BEL", "Brussels Airlines", "https://www.brusselsairlines.com/"],
  IB: ["IBE", "Iberia", "https://www.iberia.com/"],
  VY: ["VLG", "Vueling", "https://www.vueling.com/"],
  TP: ["TAP", "TAP Air Portugal", "https://www.flytap.com/"],
  AZ: ["ITY", "ITA Airways", "https://www.ita-airways.com/"],
  SK: ["SAS", "SAS", "https://www.flysas.com/"],
  FI: ["ICE", "Icelandair", "https://www.icelandair.com/"],
  AY: ["FIN", "Finnair", "https://www.finnair.com/"],
  FR: ["RYR", "Ryanair", "https://www.ryanair.com/"],
  U2: ["EZY", "easyJet", "https://www.easyjet.com/"],
  TK: ["THY", "Turkish Airlines", "https://www.turkishairlines.com/"],
  EK: ["UAE", "Emirates", "https://www.emirates.com/"],
  QR: ["QTR", "Qatar Airways", "https://www.qatarairways.com/"],
  EY: ["ETD", "Etihad", "https://www.etihad.com/"],
  AI: ["AIC", "Air India", "https://www.airindia.com/"],
  "6E": ["IGO", "IndiGo", "https://www.goindigo.in/"],
  SQ: ["SIA", "Singapore Airlines", "https://www.singaporeair.com/"],
  CX: ["CPA", "Cathay Pacific", "https://www.cathaypacific.com/"],
  JL: ["JAL", "Japan Airlines", "https://www.jal.co.jp/"],
  NH: ["ANA", "ANA", "https://www.ana.co.jp/"],
  KE: ["KAL", "Korean Air", "https://www.koreanair.com/"],
  QF: ["QFA", "Qantas", "https://www.qantas.com/"],
  NZ: ["ANZ", "Air New Zealand", "https://www.airnewzealand.com/"],
};

export const AIRLINE_CODES = Object.keys(AIRLINES);
export const airlineName = (code: string | undefined): string | null => (code && AIRLINES[code]?.[1]) || null;

/** The airline an email or sender names, by its first match: "Delta Air Lines" is DL. */
const NAMES = Object.entries(AIRLINES).map(([code, [, name]]): [string, RegExp] => [code, new RegExp(String.raw`\b${name}\b`, "i")]);
export const airlineNamed = (name: string): string | null => NAMES.find(([, shape]) => shape.test(name))?.[0] ?? null;

const parts = (number: string | null) => /^(\w\w) (\d{1,4})$/.exec(number ?? "");

/** Where a flight is, on FlightAware. Made from the number alone, never taken from the email, so a forged one can't choose where a tap goes. */
export function flightStatusUrl(number: string | null): string | null {
  const [, code, digits] = parts(number) ?? [];
  return code && AIRLINES[code] ? `https://www.flightaware.com/live/flight/${AIRLINES[code][0]}${digits}` : null;
}

export const checkInUrl = (number: string | null): string | null => AIRLINES[parts(number)?.[1] ?? ""]?.[2] ?? null;
