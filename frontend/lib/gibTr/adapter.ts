// The connector interface every Turkish special integrator (özel entegratör) adapter implements.
// Get-ly builds and checks the UBL-TR invoice; the integrator signs it with the company's financial seal,
// sends it to GİB (e-Fatura) or reports it (e-Arşiv), and answers status questions.

export type TrSendInput = {
  xml: string;                       // unsigned UBL-TR 1.2 invoice
  profile: 'TEMELFATURA' | 'TICARIFATURA' | 'EARSIVFATURA';
  uuid: string;
  number: string;
  local_id: string;                  // our document id, for the integrator's log
  buyer_vkn: string;
  buyer_name: string;
  buyer_alias?: string | null;       // e-Fatura postbox (urn:mail:defaultpk@...)
  buyer_email?: string | null;
  earsiv_delivery?: 'ELEKTRONIK' | 'KAGIT';
};

export type TrSendResult =
  | { ok: true; id: string | null; number: string | null; scenario?: string | null; raw?: string }
  | { ok: false; retry: boolean; message: string; raw?: string };

export type TrStatus = { id: string; code?: string; state: 'pending' | 'sent' | 'accepted' | 'rejected' | 'cancelled' | 'unknown'; message: string };

export interface TrAdapter {
  name: string;
  whoAmI(): Promise<{ ok: boolean; message: string; vkn?: string | null; title?: string | null }>;
  isEInvoiceUser(vkn: string): Promise<{ ok: true; registered: boolean; alias?: string | null } | { ok: false; message: string }>;
  send(input: TrSendInput): Promise<TrSendResult>;
  status(ids: string[]): Promise<TrStatus[]>;
}
