"""MedLedger threat model (OWASP pytm)."""
from pytm import TM, Actor, Boundary, Dataflow, Datastore, Server, Data, Classification

tm = TM('MedLedger Records Platform')
tm.description = 'Three-tier health records platform with central IAM and internal PKI.'

internet  = Boundary('Internet')
dmz       = Boundary('DMZ')
app_zone  = Boundary('Application Zone')
data_zone = Boundary('Data Zone')

clinician = Actor('Clinician')
clinician.inBoundary = internet

ops_admin = Actor('Ops Administrator')
ops_admin.inBoundary = internet

proxy = Server('Reverse Proxy nginx')
proxy.inBoundary = dmz
proxy.controls.isHardened = True

api = Server('Records API')
api.inBoundary = app_zone
api.controls.sanitizesInput = False
api.controls.hasAccessControl = True

db = Datastore('PostgreSQL')
db.inBoundary = data_zone
db.isSQL = True
db.controls.isEncryptedAtRest = False

phi = Data('Patient health records', classification=Classification.SENSITIVE)
creds = Data('Bearer tokens', classification=Classification.SECRET)

f1 = Dataflow(clinician, proxy, 'HTTPS records request')
f1.protocol = 'HTTPS'; f1.dstPort = 8443; f1.controls.isEncrypted = True; f1.data = [phi, creds]

f2 = Dataflow(proxy, api, 'Proxied API request')
f2.protocol = 'HTTP'; f2.dstPort = 8080; f2.controls.isEncrypted = False; f2.data = phi

f3 = Dataflow(api, db, 'SQL query')
f3.protocol = 'PostgreSQL'; f3.dstPort = 5432; f3.controls.isEncrypted = False; f3.data = phi

f4 = Dataflow(ops_admin, proxy, 'mTLS admin request')
f4.protocol = 'HTTPS'; f4.dstPort = 8443; f4.controls.isEncrypted = True

# ---- IAM Zone (Step 1.3) ----
iam_zone = Boundary('IAM Zone')

keycloak = Server('Keycloak IdP')
keycloak.inBoundary = iam_zone

opa = Server('OPA PDP')
opa.inBoundary = iam_zone

f5 = Dataflow(clinician, keycloak, 'Token request')
f5.protocol = 'HTTPS'; f5.dstPort = 8081; f5.controls.isEncrypted = True; f5.data = creds

f6 = Dataflow(api, opa, 'Authz decision')
f6.protocol = 'HTTP'; f6.dstPort = 8181

if __name__ == '__main__':
    tm.process()
