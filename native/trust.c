/*
Author: WaterRun
Date: 2026-12-30
File: trust.c
Description: Asks Windows about a server certificate whose issuer the built-in list does not know: the authority of a company, or a public one founded after this program was built. Called on network worker threads.
*/
/* Asks the header for the time limit among the later fields of CERT_CHAIN_PARA. */
#define CERT_CHAIN_PARA_HAS_EXTRA_FIELDS
#include "yaca.h"

#include <mbedtls/x509_crt.h>
#include <wincrypt.h>

/* Milliseconds that Windows may spend on fetching a missing authority. */
#define FETCH_MS 8000

/* Signature of CertOpenStore, looked up at run time.
 * @param provider LPCSTR Kind of store.
 * @param encoding DWORD Unused by a store in memory.
 * @param legacy HCRYPTPROV_LEGACY Unused, zero.
 * @param flags DWORD Unused, zero.
 * @param extra const_void* Unused, NULL.
 * @return HCERTSTORE store Store, or NULL.
 */
typedef HCERTSTORE (WINAPI *open_store_fn)(LPCSTR provider, DWORD encoding, HCRYPTPROV_LEGACY legacy, DWORD flags,
                                           const void *extra);

/* Signature of CertAddEncodedCertificateToStore, looked up at run time.
 * @param store HCERTSTORE Store to extend.
 * @param encoding DWORD Encoding of the certificate.
 * @param bytes const_BYTE* Certificate in DER form.
 * @param size DWORD Length of the certificate.
 * @param disposition DWORD CERT_STORE_ADD_ALWAYS.
 * @param added PCCERT_CONTEXT* Receives the certificate, or NULL.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *add_certificate_fn)(HCERTSTORE store, DWORD encoding, const BYTE *bytes, DWORD size, DWORD disposition,
                                          PCCERT_CONTEXT *added);

/* Signature of CertGetCertificateChain, looked up at run time.
 * @param engine HCERTCHAINENGINE NULL for the current user.
 * @param leaf PCCERT_CONTEXT Certificate of the server.
 * @param when LPFILETIME NULL for now.
 * @param others HCERTSTORE Certificates sent along.
 * @param wanted PCERT_CHAIN_PARA Purpose of the chain.
 * @param flags DWORD Zero, no revocation check.
 * @param reserved LPVOID NULL.
 * @param chain PCCERT_CHAIN_CONTEXT* Receives the chain.
 * @return BOOL result Nonzero when a chain was built, trusted or not.
 */
typedef BOOL (WINAPI *build_chain_fn)(HCERTCHAINENGINE engine, PCCERT_CONTEXT leaf, LPFILETIME when, HCERTSTORE others,
                                      PCERT_CHAIN_PARA wanted, DWORD flags, LPVOID reserved, PCCERT_CHAIN_CONTEXT *chain);

/* Signature of CertVerifyCertificateChainPolicy, looked up at run time.
 * @param policy LPCSTR CERT_CHAIN_POLICY_SSL.
 * @param chain PCCERT_CHAIN_CONTEXT Chain to judge.
 * @param question PCERT_CHAIN_POLICY_PARA Role of the certificate.
 * @param answer PCERT_CHAIN_POLICY_STATUS Receives the verdict.
 * @return BOOL result Nonzero when the policy could be applied.
 */
typedef BOOL (WINAPI *judge_chain_fn)(LPCSTR policy, PCCERT_CHAIN_CONTEXT chain, PCERT_CHAIN_POLICY_PARA question,
                                      PCERT_CHAIN_POLICY_STATUS answer);

/* Signature of CertFreeCertificateChain, looked up at run time.
 * @param chain PCCERT_CHAIN_CONTEXT Chain to release.
 * @return VOID result No value.
 */
typedef VOID (WINAPI *free_chain_fn)(PCCERT_CHAIN_CONTEXT chain);

/* Signature of CertFreeCertificateContext, looked up at run time.
 * @param certificate PCCERT_CONTEXT Certificate to release.
 * @return BOOL result Always nonzero.
 */
typedef BOOL (WINAPI *free_certificate_fn)(PCCERT_CONTEXT certificate);

/* Signature of CertCloseStore, looked up at run time.
 * @param store HCERTSTORE Store to release.
 * @param flags DWORD Zero.
 * @return BOOL result Nonzero on success.
 */
typedef BOOL (WINAPI *close_store_fn)(HCERTSTORE store, DWORD flags);

/* Lets Windows judge the certificate of a server. The name in it must have been checked before.
 * @param chain const_mbedtls_x509_crt* Certificates as sent, the one of the server first.
 * @return int result Nonzero when Windows accepts the chain for a server now, 0 otherwise or without the functions.
 * @effect Reads the certificate stores of Windows, which may fetch a missing public authority. The library stays loaded,
 * because it watches the stores from then on.
 */
int yaca_windows_trusts(const mbedtls_x509_crt *chain)
{
  WCHAR path[MAX_PATH];
  UINT length = GetSystemDirectoryW(path, MAX_PATH);
  if (!length || length >= MAX_PATH - 14) return 0;
  lstrcatW(path, L"\\crypt32.dll");
  HMODULE dll = LoadLibraryW(path);
  if (!dll) return 0;
  open_store_fn open_store = (open_store_fn)(void *)GetProcAddress(dll, "CertOpenStore");
  add_certificate_fn add = (add_certificate_fn)(void *)GetProcAddress(dll, "CertAddEncodedCertificateToStore");
  build_chain_fn build = (build_chain_fn)(void *)GetProcAddress(dll, "CertGetCertificateChain");
  judge_chain_fn judge = (judge_chain_fn)(void *)GetProcAddress(dll, "CertVerifyCertificateChainPolicy");
  free_chain_fn free_chain = (free_chain_fn)(void *)GetProcAddress(dll, "CertFreeCertificateChain");
  free_certificate_fn free_certificate = (free_certificate_fn)(void *)GetProcAddress(dll, "CertFreeCertificateContext");
  close_store_fn close_store = (close_store_fn)(void *)GetProcAddress(dll, "CertCloseStore");
  if (!open_store || !add || !build || !judge || !free_chain || !free_certificate || !close_store) return 0;
  HCERTSTORE store = open_store(CERT_STORE_PROV_MEMORY, 0, 0, 0, NULL);
  PCCERT_CONTEXT leaf = NULL;
  PCCERT_CHAIN_CONTEXT built = NULL;
  int trusted = 0;
  if (!store) return 0;
  for (const mbedtls_x509_crt *item = chain; item; item = item->next)
    if (item->raw.len) add(store, X509_ASN_ENCODING, item->raw.p, (DWORD)item->raw.len, CERT_STORE_ADD_ALWAYS, leaf ? NULL : &leaf);
  if (leaf) {
    LPSTR purposes[1] = {(LPSTR)szOID_PKIX_KP_SERVER_AUTH};
    CERT_CHAIN_PARA wanted;
    memset(&wanted, 0, sizeof(wanted));
    wanted.cbSize = sizeof(wanted);
    wanted.RequestedUsage.dwType = USAGE_MATCH_TYPE_OR;
    wanted.RequestedUsage.Usage.cUsageIdentifier = 1;
    wanted.RequestedUsage.Usage.rgpszUsageIdentifier = purposes;
    wanted.dwUrlRetrievalTimeout = FETCH_MS;
    int answered = build(NULL, leaf, NULL, store, &wanted, 0, NULL, &built);
    if (!answered) {
      /* Windows 2000 knows the first fields only. */
      wanted.cbSize = offsetof(CERT_CHAIN_PARA, RequestedIssuancePolicy);
      answered = build(NULL, leaf, NULL, store, &wanted, 0, NULL, &built);
    }
    if (answered) {
      HTTPSPolicyCallbackData role;
      CERT_CHAIN_POLICY_PARA question;
      CERT_CHAIN_POLICY_STATUS answer;
      memset(&role, 0, sizeof(role));
      memset(&question, 0, sizeof(question));
      memset(&answer, 0, sizeof(answer));
      role.cbStruct = sizeof(role);
      role.dwAuthType = AUTHTYPE_SERVER;
      question.cbSize = sizeof(question);
      question.pvExtraPolicyPara = &role;
      answer.cbSize = sizeof(answer);
      trusted = judge(CERT_CHAIN_POLICY_SSL, built, &question, &answer) && answer.dwError == 0;
      free_chain(built);
    }
    free_certificate(leaf);
  }
  close_store(store, 0);
  return trusted;
}
