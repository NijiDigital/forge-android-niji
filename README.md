# Forge Android

Briques partagées des projets Android Niji : la **pipeline de merge request sur GitLab CI** et la
**livraison sur Codemagic**, sans rien dupliquer dans chaque projet.

- GitLab CI : formatage (ktlint) et lint (detekt) en ratchet, tests unitaires, SonarQube (sur le
  runner ou sur Codemagic).
- Codemagic : génération de l'artefact d'une variante, publication Firebase ou Play Store.
- **Aucun job GitLab ne conserve d'artefact** : les rapports sont imprimés dans le log du job, les
  artefacts de build restent sur Codemagic.

## Contenu

| Fichier | Rôle |
|---|---|
| `ci/gitlab/forge.gitlab-ci.yml` | jobs cachés `.forge_*` à étendre depuis le `.gitlab-ci.yml` du projet |
| `ci/codemagic/codemagic.template.yaml` | workflows de livraison à copier dans le `codemagic.yaml` du projet |
| `scripts/common.sh` | chemins et helpers partagés par les scripts |
| `scripts/secrets.sh` | installe SOPS, déchiffre les secrets (age) et exporte les variables du job |
| `scripts/lint.sh` | `./gradlew detekt` avec la politique du projet |
| `scripts/ktlint-check.sh` | ratchet ktlint : `--staged` (hook) ou `--base <rev>` (CI) |
| `scripts/detekt-check.sh` | detekt : `--staged` (hook, tolérance zéro) ou `--base <rev>` (CI, ratchet) |
| `scripts/ktlint-format.sh` | formatage ktlint en CLI, sans IDE |
| `scripts/test.sh` | tests unitaires |
| `scripts/test_sonar.sh` | tests, couverture et analyse SonarQube en un seul appel Gradle |
| `scripts/codemagic-run.sh` | lance un workflow Codemagic par l'API et attend son résultat (`.forge_codemagic_test_sonar`) |
| `scripts/send_metrics.sh` | analyse SonarQube seule, avec décoration de la merge request |
| `scripts/build.sh` | build d'une variante (`apk` ou `aab`), utilisé par Codemagic |
| `scripts/lint-build/` | build Gradle autonome qui porte ktlint et detekt hors du build projet |

## Installation dans un projet

### 1. Ajouter la forge

```bash
git submodule add https://github.com/NijiDigital/forge-android-niji.git forge
git submodule update --init --recursive
```

Codemagic initialise les sous-modules au clone : les scripts de la forge sont donc disponibles
pendant les builds.

### 2. Copier le template GitLab CI

GitLab résout les `include` avant de cloner le dépôt : il ne peut pas lire un fichier du
sous-module. On copie donc le template dans le projet, et on le recopie à chaque mise à jour.

```bash
mkdir -p .gitlab
cp forge/ci/gitlab/forge.gitlab-ci.yml .gitlab/
```

### 3. Écrire le `.gitlab-ci.yml` du projet

```yaml
include:
  - local: .gitlab/forge.gitlab-ci.yml

workflow:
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

detekt:
  extends: .forge_detekt

test-sonar:
  extends: .forge_test_sonar
  variables:
    FORGE_TEST_SONAR_TASKS: "testDevRealDebug compileDevMockDebugUnitTestKotlin koverXmlReportSonarCoverage detekt sonar"
```

`test-sonar` démarre en même temps que `ktlint` et `detekt` (`needs: []` dans la forge) : ajouter
`needs: [ktlint, detekt]` sur le job pour attendre le lint et épargner un runner quand il échoue.

`ktlint` et `detekt` sont des ratchets : ils comparent les fichiers Kotlin touchés par la MR à la
merge base et n'échouent que sur de nouvelles violations. Ils tournent dans le build de lint
autonome, sans secrets. La tâche `detekt` de `test-sonar` produit en plus les rapports de tout le
projet pour Sonar. `.forge_lint` (detekt sur tout le projet, dans son build) reste disponible.

### 4. Écrire le `codemagic.yaml` du projet

Copier les workflows de `ci/codemagic/codemagic.template.yaml` et remplacer les placeholders
(identifiants Firebase, groupe de testeurs, piste Play, e-mail de notification). Les workflows
appellent `bash forge/scripts/build.sh` : la variante et le type d'artefact sont des variables
(`FORGE_VARIANT`, `FORGE_BUILD_TYPE`).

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

| Variable | Défaut | Rôle |
|---|---|---|
| `FORGE_ANDROID_IMAGE` | `cimg/android:2026.11.4` | image des jobs GitLab (JDK 21 + SDK Android) |
| `FORGE_DETEKT_CONFIG` | `detekt/detekt-config.yml` | politique detekt |
| `FORGE_TEST_TASKS` | `test` | tâches Gradle de `.forge_tests` |
| `FORGE_SONAR_TASKS` | `sonar` | tâches Gradle de `.forge_sonar` |
| `FORGE_TEST_SONAR_TASKS` | `test koverXmlReportSonarCoverage sonar` | tâches Gradle de `.forge_test_sonar` |
| `FORGE_GRADLE_MAX_WORKERS` | `2` | `--max-workers` de Gradle sur CI (borne la mémoire du runner) |
| `FORGE_TEST_MAX_FORKS` | `1` sur CI | JVM de test en parallèle (`maxParallelForks`, à lire dans le Gradle du projet) |
| `FORGE_SECRETS_FILE` | `secrets/mr.env.enc` | fichier de secrets chiffré SOPS |
| `FORGE_SECRETS_ENABLED` | `true` | `false` pour ignorer l'étape SOPS |
| `FORGE_SOPS_VERSION` | `3.13.3` | version de SOPS téléchargée si absente de l'image |
| `FORGE_SOPS_SHA256` | _(empreinte de la 3.13.3)_ | SHA-256 du binaire `linux.amd64`, obligatoire si la version change |
| `FORGE_VARIANT` | — | variante Gradle de `build.sh` (obligatoire) |
| `FORGE_BUILD_TYPE` | `apk` | `apk` (`assemble`) ou `aab` (`bundle`) |
| `FORGE_GRADLE_MODULE` | `:app` | module Gradle à construire |
| `FORGE_VERSION_CODE_PREFIX` | _(vide)_ | ajouté au numéro de build pour `-PversionCode` |
| `FORGE_GRADLE_ARGS` | _(vide)_ | arguments Gradle supplémentaires |
| `SOPS_AGE_KEY` | — | clé privée age, variable masquée (GitLab ou groupe Codemagic `sopsCredentials`) |

## Secrets (SOPS + age)

Les secrets sont versionnés chiffrés et déchiffrés par `scripts/secrets.sh` au début des jobs qui
évaluent le build du projet (`.forge_lint`, `.forge_tests`, `.forge_test_sonar`, `.forge_sonar`), ou
du workflow Codemagic `mr_test_sonar`. `.forge_ktlint`, `.forge_detekt` et
`.forge_codemagic_test_sonar` n'en ont pas besoin.

```bash
age-keygen -o ~/.config/sops/age/keys.txt          # clé privée, jamais commitée
# recopier la clé publique dans .sops.yaml (age1...)

cp secrets/mr.env.example secrets/mr.env             # renseigner les valeurs
sops --encrypt --input-type dotenv --output-type dotenv secrets/mr.env > secrets/mr.env.enc
git add secrets/mr.env.enc
```

`SOPS_AGE_KEY` contient `~/.config/sops/age/keys.txt` et se déclare là où le build tourne :

- **GitLab**, si un job étend `.forge_test_sonar` (ou un autre job qui évalue le build) : variable
  **masquée** obligatoirement, **protégée** seulement si les branches de merge request sont couvertes
  par les règles de branches protégées, sinon les jobs ne la verront pas ;
- **Codemagic**, si les tests passent par `.forge_codemagic_test_sonar` : groupe de variables
  `sopsCredentials`, en secret. Elle n'a alors rien à faire dans GitLab.

Conserver la clé privée ailleurs (gestionnaire de mots de passe de l'équipe) : sans elle, plus
personne ne peut déchiffrer ni modifier `secrets/mr.env.enc`.

## Utilisation locale

```bash
forge/scripts/ktlint-check.sh --staged            # ratchet index vs HEAD
forge/scripts/detekt-check.sh --staged            # detekt sur les fichiers indexés
forge/scripts/detekt-check.sh --base develop      # ratchet detekt, comme en CI
forge/scripts/ktlint-format.sh <fichiers>         # formatage, puis réindexer
forge/scripts/lint.sh                             # detekt
FORGE_TEST_TASKS=testDevRealDebug forge/scripts/test.sh
FORGE_TEST_SONAR_TASKS="testDevRealDebug compileDevMockDebugUnitTestKotlin koverXmlReportSonarCoverage detekt sonar" forge/scripts/test_sonar.sh
FORGE_SONAR_TASKS="koverXmlReportSonarCoverage detekt sonar" forge/scripts/send_metrics.sh
FORGE_VARIANT=devRealDebug FORGE_BUILD_TYPE=apk forge/scripts/build.sh
```

Les commandes Gradle exigent les variables du projet (voir la section Secrets), sinon la
configuration échoue avant la tâche.

## Mise à jour et extraction

Mise à jour d'un projet :

```bash
git submodule update --remote forge
cp forge/ci/gitlab/forge.gitlab-ci.yml .gitlab/
git add forge .gitlab/forge.gitlab-ci.yml
git commit -m "chore: update android forge"
```

Tant que la forge n'a pas son dépôt dédié, elle vit dans `forge/` du projet. Pour l'extraire :

```bash
# depuis le projet qui héberge la forge
git subtree split --prefix forge -b forge-export
git push <url-du-depot-forge> forge-export:main
```

puis remplacer le dossier par le sous-module dans chaque projet consommateur.

## Tests + Sonar sur Codemagic

Quand les runners GitLab manquent de mémoire, `.forge_codemagic_test_sonar` remplace
`.forge_test_sonar` : le job GitLab (runner shell, `sh` + `curl` seulement) lance le workflow
`mr_test_sonar` par l'API Codemagic, puis interroge son statut toutes les 30 s et se termine
avec son résultat. La merge request reste donc bloquée par un échec, sans script de statut
côté Codemagic. Un job GitLab annulé annule le build Codemagic : l'`after_script`
(`codemagic-run.sh --cancel`) tourne même sur un job annulé et annule le build dont l'id a été
gardé dans `.codemagic-build-id`.

Pour qu'un lint en échec arrête aussi le build, le projet ajoute à son `workflow` :

```yaml
workflow:
  auto_cancel:
    on_job_failure: all # un job en échec annule ceux qui tournent encore
```

Le contexte de la merge request (`CI_MERGE_REQUEST_IID`, branches source et cible) est passé
au build sous les noms GitLab : `common.sh` construit les paramètres Sonar comme sur GitLab.

Mise en place :

1. Copier le workflow `mr_test_sonar` de `ci/codemagic/codemagic.template.yaml` dans le
   `codemagic.yaml` du projet.
2. Codemagic : créer le groupe de variables `sopsCredentials` avec `SOPS_AGE_KEY` (secret).
   `envVars` doit porter ce que le build lit hors du fichier SOPS.
3. GitLab, variables CI/CD : `CM_API_TOKEN` (masquée ; Codemagic, *Integrations > Codemagic
   API*) et `FORGE_CODEMAGIC_APP_ID` (dans l'URL de l'application Codemagic).
4. Dans `.gitlab-ci.yml` :

```yaml
test-sonar:
  extends: .forge_codemagic_test_sonar
  stage: test
  tags:
    - shared-ci-shell # runner shell : pas d'image, juste curl
  variables:
    FORGE_CODEMAGIC_WORKFLOW: mr_test_sonar
```

Le workflow lève le bridage prévu pour les runners GitLab, dimensionné pour `linux_x2`
(8 vCPU, 32 Go) : `FORGE_GRADLE_MAX_WORKERS=8`, `FORGE_TEST_MAX_FORKS=4` (JVM de test en
parallèle, lu par le Gradle du projet) et 8 Go pour le processus Gradle. À ajuster si
l'`instance_type` change.

Chaque pipeline de MR consomme alors des minutes Codemagic.
