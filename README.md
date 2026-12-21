# Forge Android

Briques partagées des projets Android Niji : la **pipeline de merge request** (GitLab CI +
Codemagic) et la **livraison sur Codemagic**, sans rien dupliquer dans chaque projet.

- **GitLab CI** : formatage (ktlint) et lint (detekt) en ratchet, puis tests unitaires et
  SonarQube lancés sur Codemagic, dont GitLab attend le résultat.
- **Codemagic** : tests + Sonar des merge requests, génération de l'artefact d'une variante,
  publication Firebase ou Play Store.
- **Aucun job GitLab ne conserve d'artefact** : les rapports sont imprimés dans le log du job.

Le template GitLab est **autonome** : il n'exécute aucun script de la forge, ne clone pas le
sous-module et se passe de Gradle (les ratchets lancent directement les CLI ktlint et detekt).
Les scripts de la forge servent à Codemagic (qui clone le sous-module) et au poste du
développeur (hook `pre-commit`).

## Contenu

| Fichier | Rôle |
|---|---|
| `ci/gitlab/forge.gitlab-ci.yml` | template GitLab autonome : jobs cachés `.forge_ktlint`, `.forge_detekt`, `.forge_codemagic_test_sonar` |
| `ci/codemagic/codemagic.template.yaml` | workflows Codemagic à copier : `mr_test_sonar` et livraisons |
| `scripts/common.sh` | chemins et helpers partagés par les scripts |
| `scripts/secrets.sh` | installe SOPS, déchiffre les secrets (age) et exporte les variables |
| `scripts/test_sonar.sh` | scan MobSFScan, puis tests, couverture et analyse SonarQube en un seul appel Gradle (Codemagic) |
| `config/mobsfscan.mobsf` | configuration MobSFScan par défaut, quand le projet n'a pas de `.mobsf` à sa racine |
| `scripts/build.sh` | build d'une variante (`apk` ou `aab`), utilisé par Codemagic |
| `scripts/ktlint-check.sh` | ratchet ktlint : `--staged` (hook) ou `--base <rev>` |
| `scripts/detekt-check.sh` | detekt : `--staged` (hook, tolérance zéro) ou `--base <rev>` (ratchet) |
| `scripts/ktlint-format.sh` | formatage ktlint en CLI, sans IDE |
| `scripts/lint.sh`, `test.sh`, `send_metrics.sh` | detekt, tests ou Sonar seuls, dans le build du projet (usage local) |
| `scripts/lint-build/` | build Gradle autonome qui porte ktlint et detekt hors du build projet (hook) |

## Installation dans un projet

### 1. Ajouter la forge

```bash
git submodule add https://github.com/NijiDigital/forge-android-niji.git forge
git submodule update --init --recursive
```

Codemagic clone le sous-module avec le dépôt (le dépôt de la forge est public).

### 2. Copier le template GitLab CI

GitLab résout les `include` avant de cloner le dépôt : on copie le template dans le projet, et
on le recopie à chaque mise à jour de la forge.

```bash
mkdir -p .gitlab
cp forge/ci/gitlab/forge.gitlab-ci.yml .gitlab/
```

### 3. Écrire le `.gitlab-ci.yml` du projet

```yaml
include:
  - local: .gitlab/forge.gitlab-ci.yml

workflow:
  auto_cancel:
    on_job_failure: all # un lint en échec annule test-sonar, donc le build Codemagic
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event" && $CI_MERGE_REQUEST_TITLE =~ /^(Draft:|WIP:)/
      when: never
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"

stages:
  - lint
  - test

default:
  tags:
    - shared-ci

ktlint:
  extends: .forge_ktlint
  stage: lint

detekt:
  extends: .forge_detekt
  stage: lint

test-sonar:
  extends: .forge_codemagic_test_sonar
  stage: test
  tags:
    - shared-ci-shell # runner shell : le job ne fait que des appels curl
  variables:
    FORGE_CODEMAGIC_WORKFLOW: mr_test_sonar
```

Les trois jobs démarrent ensemble (`needs: []` sur `test-sonar`).

- **`ktlint` / `detekt`** : ratchets. Ils téléchargent le CLI officiel (version et SHA-256
  figés dans le template, mis en cache), comparent chaque fichier Kotlin touché par la MR à sa
  version sur la merge base (`$CI_MERGE_REQUEST_DIFF_BASE_SHA`) et n'échouent que si le fichier
  gagne des constats. ktlint lit le `.editorconfig` du projet, detekt sa politique
  (`FORGE_DETEKT_CONFIG`) resserrée à zéro tolérance pour que chaque constat soit compté. Pas de
  build Gradle, pas de secrets, pas de résolution de types.
- **`test-sonar`** : lance par l'API Codemagic le workflow `mr_test_sonar` sur la branche de la
  MR, interroge son statut toutes les 30 s et se termine avec son résultat : un échec bloque la
  MR. Le contexte de la MR (`CI_MERGE_REQUEST_IID`, branches source et cible) est passé au build
  sous les noms GitLab, `common.sh` en tire les paramètres Sonar. L'analyse d'une MR attend la
  quality gate (`sonar.qualitygate.wait`) : une gate en échec fait échouer le build, donc bloque
  la MR. L'`after_script`, exécuté même
  sur un job annulé (nouveau commit, ou lint en échec avec `auto_cancel`), annule le build.

Variables CI/CD GitLab : `CM_API_TOKEN` (masquée ; Codemagic, *Integrations > Codemagic API*)
et `FORGE_CODEMAGIC_APP_ID` (dans l'URL de l'application Codemagic).

### 4. Écrire le `codemagic.yaml` du projet

Copier les workflows de `ci/codemagic/codemagic.template.yaml` et remplacer les placeholders
(identifiants Firebase, groupe de testeurs, piste Play, e-mail de notification).

- `mr_test_sonar` : récupère l'historique git complet (lignes nouvelles pour Sonar), déchiffre
  les secrets puis lance `forge/scripts/test_sonar.sh`. Le script récupère la branche cible de
  la MR (sans elle, Sonar ne voit aucun fichier modifié et ne remonte aucune issue sur la MR),
  lance MobSFScan (installé dans un venv, `~/.cache/forge-mobsfscan`) et passe son rapport à
  Sonar en issues externes (`sonar.externalIssuesReportPaths`), puis lance Gradle. Dimensionné pour `linux_x2` (8 vCPU,
  32 Go) : `FORGE_GRADLE_MAX_WORKERS=8`, `FORGE_TEST_MAX_FORKS=4`, 8 Go pour Gradle.
- `weekly_sonar` : analyse Sonar planifiée d'une branche (`develop` par exemple), à planifier
  dans l'interface Codemagic (onglet *Scheduled builds*, heure UTC, une branche par
  planification). Le build analyse sa branche (`FORGE_SONAR_BRANCH`, soit `sonar.branch.name`).
- Livraisons : `bash forge/scripts/build.sh`, la variante et le type d'artefact sont des
  variables (`FORGE_VARIANT`, `FORGE_BUILD_TYPE`).

Chaque pipeline de MR consomme des minutes Codemagic.

### 5. Fournir les politiques du projet

La forge ne fixe pas le style : elle lit les fichiers du projet.

- `.editorconfig` : style Kotlin (ktlint et l'IDE).
- `detekt/detekt-config.yml` : politique detekt, surchargeable avec `FORGE_DETEKT_CONFIG`.

### 6. Hook pre-commit (optionnel)

```sh
git config core.hooksPath .githooks
```

avec un `.githooks/pre-commit` exécutable :

```sh
#!/bin/sh
ROOT_DIR="$(git rev-parse --show-toplevel)"
STATUS=0
"$ROOT_DIR/forge/scripts/ktlint-check.sh" --staged || STATUS=1
"$ROOT_DIR/forge/scripts/detekt-check.sh" --staged || STATUS=1
exit "$STATUS"
```

## Variables

Template GitLab :

| Variable | Défaut | Rôle |
|---|---|---|
| `FORGE_ANDROID_IMAGE` | `cimg/android:2026.11.4` | image des ratchets (JDK + git) |
| `FORGE_DETEKT_CONFIG` | `detekt/detekt-config.yml` | politique detekt |
| `FORGE_KTLINT_VERSION` / `FORGE_KTLINT_SHA256` | `1.8.0` / _(empreinte de la 1.8.0)_ | CLI ktlint ; empreinte obligatoire si la version change |
| `FORGE_DETEKT_VERSION` / `FORGE_DETEKT_SHA256` | `1.23.8` / _(empreinte de la 1.23.8)_ | `detekt-cli-<version>-all.jar` ; idem |
| `CM_API_TOKEN` | — | token de l'API Codemagic, variable masquée |
| `FORGE_CODEMAGIC_APP_ID` | — | identifiant de l'application Codemagic |
| `FORGE_CODEMAGIC_WORKFLOW` | — | workflow Codemagic lancé par `test-sonar` |
| `FORGE_CODEMAGIC_POLL` | `30` | secondes entre deux lectures du statut |

Scripts (Codemagic, poste local) :

| Variable | Défaut | Rôle |
|---|---|---|
| `FORGE_TEST_SONAR_TASKS` | `test koverXmlReportSonarCoverage sonar` | tâches Gradle de `test_sonar.sh` |
| `FORGE_TEST_TASKS` / `FORGE_SONAR_TASKS` | `test` / `sonar` | tâches de `test.sh` / `send_metrics.sh` |
| `FORGE_GRADLE_MAX_WORKERS` | `2` | `--max-workers` de Gradle quand `CI` est défini |
| `FORGE_TEST_MAX_FORKS` | `1` sur CI | JVM de test en parallèle (`maxParallelForks`, à lire dans le Gradle du projet) |
| `FORGE_GRADLE_ARGS` | _(vide)_ | arguments Gradle supplémentaires |
| `FORGE_SONAR_BRANCH` | _(vide)_ | branche analysée hors MR (`sonar.branch.name`) ; vide : branche principale Sonar |
| `FORGE_SONAR_QUALITYGATE_WAIT` | `true` | en MR, attendre la quality gate et échouer avec elle ; `false` : gate informative |
| `FORGE_MOBSFSCAN` | `true` | `false` pour ne pas lancer MobSFScan dans `test_sonar.sh`. Une merge request ne scanne que ses fichiers modifiés ; les autres analyses scannent tout le projet |
| `FORGE_MOBSFSCAN_VENV` | `~/.cache/forge-mobsfscan` | venv où MobSFScan est installé sur CI |
| `FORGE_SECRETS_FILE` | `secrets/mr.env.enc` | fichier de secrets chiffré SOPS |
| `FORGE_SECRETS_ENABLED` | `true` | `false` pour ignorer l'étape SOPS |
| `FORGE_SOPS_VERSION` / `FORGE_SOPS_SHA256` | `3.13.3` / _(empreinte de la 3.13.3)_ | SOPS téléchargé si absent ; empreinte obligatoire si la version change |
| `FORGE_VARIANT` | — | variante Gradle de `build.sh` (obligatoire) |
| `FORGE_BUILD_TYPE` | `apk` | `apk` (`assemble`) ou `aab` (`bundle`) |
| `FORGE_GRADLE_MODULE` | `:app` | module Gradle à construire |
| `FORGE_VERSION_CODE_PREFIX` | _(vide)_ | ajouté au numéro de build pour `-PversionCode` |
| `SOPS_AGE_KEY` | — | clé privée age (groupe Codemagic `sopsCredentials`) |

## Secrets (SOPS + age)

Les secrets sont versionnés chiffrés et déchiffrés par `scripts/secrets.sh` dans le workflow
Codemagic `mr_test_sonar`. Aucun job GitLab ne lit de secret.

```bash
age-keygen -o ~/.config/sops/age/keys.txt          # clé privée, jamais commitée
# recopier la clé publique dans .sops.yaml (age1...)

cp secrets/mr.env.example secrets/mr.env             # renseigner les valeurs
sops --encrypt --input-type dotenv --output-type dotenv secrets/mr.env > secrets/mr.env.enc
git add secrets/mr.env.enc
```

`SOPS_AGE_KEY` (contenu de `~/.config/sops/age/keys.txt`) se déclare dans Codemagic, groupe de
variables `sopsCredentials`, en secret. Conserver aussi la clé privée dans le gestionnaire de
mots de passe de l'équipe : sans elle, plus personne ne peut déchiffrer ni modifier
`secrets/mr.env.enc`.

## Utilisation locale

```bash
forge/scripts/ktlint-check.sh --staged            # ratchet index vs HEAD
forge/scripts/detekt-check.sh --staged            # detekt sur les fichiers indexés
forge/scripts/detekt-check.sh --base develop      # ratchet detekt, comme en CI
forge/scripts/ktlint-format.sh <fichiers>         # formatage, puis réindexer
forge/scripts/lint.sh                             # detekt sur tout le projet
FORGE_TEST_TASKS=testDevRealDebug forge/scripts/test.sh
FORGE_TEST_SONAR_TASKS="testDevRealDebug koverXmlReportSonarCoverage detekt sonar" forge/scripts/test_sonar.sh
FORGE_VARIANT=devRealDebug FORGE_BUILD_TYPE=apk forge/scripts/build.sh
```

Les commandes Gradle du projet exigent ses variables (voir Secrets), sinon la configuration
échoue avant la tâche.

## Mise à jour d'un projet

```bash
git submodule update --remote forge
cp forge/ci/gitlab/forge.gitlab-ci.yml .gitlab/
git add forge .gitlab/forge.gitlab-ci.yml
git commit -m "chore(forge): update the Android forge"
```
