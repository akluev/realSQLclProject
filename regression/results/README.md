# SQLcl regression results

Generated 2026-12-04. Results are kept per **configuration**: the APEX, ORDS and database versions the tests ran against, since a new APEX or ORDS release changes what SQLcl exports and stages. The test database selects the configuration when a run starts ([configurations.json](../configurations.json)); each configuration lists the SQLcl versions tested against it, and outcomes compare only with the prior SQLcl version of the same configuration.

| Configuration | APEX | ORDS | Database | SQLcl planned | Status | Latest tested | Passed | Failed | Regressions | New issues | Fixed | Errors |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| [apex26.2](apex26.2/README.md) | 26.2 | 26.3 | 23.26.1 to 23.26.4 | 26.3.0, 26.3.1, 26.3.2 | active | 26.3.2 | 20 | 14 | 0 | 2 | 1 | 0 |
| [apex26.1](apex26.1/README.md) | 26.1 | 26.1.1 to 26.2 | 23.26.1 to 23.26.4 | 26.1.2, 26.2.2, 26.3.0, 26.3.1 | archived | 26.3.1 | 17 | 14 | 0 | 0 | 3 | 0 |
