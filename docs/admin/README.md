# Administration PERCOM — préparation du CRUD complet

## Pourquoi ce préflight existe

L’interface Admin sait déjà consulter les fiches, les exporter, les valider,
demander une correction et enregistrer une régularisation. Les opérations plus
sensibles — création pour un tiers, édition complète, annulation, suppression
d’un utilisateur ou d’une structure et mutation générale des rôles — doivent
passer par des RPC atomiques et auditées.

Le dépôt ne contient pas un export complet du schéma réellement déployé. Le
fichier [`admin-crud-preflight.sql`](./admin-crud-preflight.sql) collecte donc le
contrat courant avant d’écrire ces RPC. Il est strictement en lecture seule et
ne remonte aucune ligne métier ni donnée nominative.

## Exécution

1. Ouvrir le SQL Editor du projet Supabase **PERCOM**
   `kuussvvtjjajvasfksnj`.
2. Exécuter tout le contenu de `admin-crud-preflight.sql`.
3. Télécharger le résultat JSON ou le copier dans un fichier local.
4. Ne pas publier ce résultat : il contient les définitions des fonctions et
   les règles d’accès internes, même s’il ne contient aucun secret.

Les migrations Admin `202610060001` et `202610060002` vérifient désormais une
empreinte du schéma avant tout changement. Sur une autre base, elles doivent
s’arrêter avec `BASE_INCORRECTE`. Cette garde complète la vérification visuelle
du projet dans le SQL Editor ; elle ne la remplace pas.

## Étape suivante

Les deux premières migrations versionnées, désormais déclarées exécutées par
PADES et retrouvées dans le diagnostic, sont :

- `202610060001_admin_muter_role.sql` pour le rôle et les rattachements ;
- `202610060002_admin_structures.sql` pour créer/éditer les agences, équipes et
  zones sans écriture directe du navigateur.

Le diagnostic a également révélé deux contrats de statut incompatibles avec
les fonctions en place. La migration
`202610060003_admin_invariants.sql` corrige ces invariants avant recette :

- une suspension d'utilisateur persiste `statut='bloque'`, valeur autorisée par
  `agents_statut_check` ;
- la clôture logique d'un objectif automatique peut persister
  `statut_objectif='supprime'`, valeur déjà utilisée par le Lot 16 et ses index.

Elle ne réécrit aucune donnée existante. Elle doit être appliquée sur PERCOM
avant de tester la mutation de rôle/rattachement ou la suspension d'un compte.

Après `003`, la migration `202610060004_admin_archivage_structures.sql`
installe l'archivage audité des équipes et zones. Elle ajoute `zones.actif`,
empêche les rattachements futurs vers des structures inactives et retire à une
session web le droit d'appeler l'ancien DELETE dur d'équipe. Elle doit être
appliquée avant d'utiliser les boutons Archiver/Réactiver de l'interface.

La migration suivante, `202610060005_admin_fiches.sql`, ajoute la création,
l'édition et l'annulation administrative des fiches. Elle crée un historique
de contrepassation des régularisations et bloque tout DELETE physique. Elle
doit précéder l'utilisation des nouveaux boutons de la rubrique Fiches.

PADES déclare les migrations `001` à `005` exécutées sur la base PERCOM. La
migration locale suivante, `202610060006_admin_archivage_utilisateurs.sql`,
ajoute l'archivage des comptes : le profil `agents` et les historiques restent
en place, tandis que la route serveur effectue exclusivement un soft delete
Supabase Auth. Elle doit être exécutée avant d'utiliser le bouton « Archiver le
compte ». Sa recette doit couvrir le dernier admin, l'auto-archivage, un chef
référent, un échec Auth puis sa reprise, et la présence des fiches après
archivage.

La migration `202610060007_admin_archivage_agences.sql` doit être exécutée
après `006`. Elle remplace l'ancien bouton d'état d'agence par un archivage
motivé et audité, refusé tant que l'agence possède encore des comptes non
archivés, équipes ou zones actives, objectifs ouverts ou modèles actifs. Elle
autorise aussi l'archivage d'une équipe dont les seuls membres restants sont
des profils déjà archivés.

La migration `202610060008_sessions_inactives_rls.sql` est le dernier
prérequis de sécurité. Elle impose un profil actif et non archivé à toute
session `authenticated`, en complément des policies métier existantes. Elle
ferme la fenêtre pendant laquelle un ancien jeton d'accès peut rester valide
après suspension ou soft delete. Elle doit être exécutée après `006` (et peut
l'être avant ou après `007`) avant toute recette d'archivage utilisateur.

Le résultat complet du préflight permet de poursuivre avec :

- création et édition d’une fiche pour un collaborateur ;
- annulation tracée d’une fiche, avec garde sur les régularisations ;
- aperçu des dépendances avant archivage/suppression ;
- archivage ou désactivation des utilisateurs et structures. Le flux
  utilisateur est préparé par `006`; le hard delete Auth et les suppressions
  physiques de profils restent interdits, car les clés étrangères observées
  peuvent supprimer des dépendances ou perdre des historiques ;
- audit dans la même transaction et droits réservés aux administrateurs actifs.
