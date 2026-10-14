# PERCOM — Contexte de reprise

Mise à jour : 6 octobre 2026. Application Next.js dans ce dépôt ; base Supabase PERCOM distincte du SIG PADES. Production : https://percom-ten.vercel.app ; GitHub Magloire0758/PERCOM, publication automatique Vercel après push main.

## État vérifié

Dernier commit publié avant cette livraison : 7d92389 (RA/Chef et Admin). Livraison du 29 septembre : attribution en masse Admin et DG via attribuer_objectifs_en_masse ; DG limitée aux agences, admin aux agents/équipes/agences. Backend corrigé déclaré par PADES, sans recette connectée par Codex. La nouvelle vue consolidée et les campagnes restent une proposition non implémentée. Ne pas assimiler compilation locale, déclaration d’exécution SQL et recette réelle.

Agent/chef/RA/DG : reporting et exports partagés, filtres, performances et ergonomie modernisés lors des lots précédents. Admin : NetworkDashboard admin + AdminWorkspace, annuaires paginés, mutations atomiques, chefs multiples et référent, objectifs quatre niveaux, droits fixes et journal. Backend Admin jusqu’au Lot 11.5 fourni ; utilisateur confirme exécution des derniers correctifs. Aucune interrogation de base ni recette concurrente par Codex.

## Décisions

Droits fixes par rôle ; pas d’éditeur role_permissions. Plusieurs chefs par équipe, une équipe par chef, chef_id = référent. Mutation vers une autre agence nettoie les zones incompatibles ; backend fait autorité. Auto-suspension interdite. Désactivation par défaut ; suppression d’équipe seulement via RPC avec dépendances vérifiées. Aucun nouveau compte admin créé depuis l’UI.

## Vérification et suite

Build, TypeScript, lint ciblé, scripts de reporting/exports/reset, recettes navigateur simulées Admin/DG/RA/Chef réussis. Faire la recette avec comptes réels et les scénarios concurrents SQL avant publication. Les exports utilisent le JWT connecté, jamais un contournement service_role.

Limites : email de connexion non modifiable dans le formulaire d’identité ; pas de mutation générique RA/DG ni de rattachement de structure existante sans contrat atomique ; pas de suppression Auth depuis le navigateur. Journal des RPC non exhaustif des créations/resets. SEC-05 stockage/cache et SEC-06 dépendances restent ouverts. Ne jamais publier .env.local ni de clés serveur.

Référence commune : ../../ARCHITECTURE.md ; rapport détaillé ../../docs/sig/RACCORDEMENT-PERCOM-ADMIN-2026-09-23.md et validation associée. Mettre à jour la documentation commune avec les changements significatifs ; préserver les validations historiques.

## Extension validée après raccordement Admin

Gestion complète des fiches, utilisateurs, agences, équipes et zones validée, avec Fiches dans Administration. Contrats manquants préparés dans ../../docs/sig/PERCOM-ADMIN-CRUD-COMPLEMENT-BACKEND-2026-09-23.md. Livraison SQL/serveur à obtenir avant raccordement des nouvelles mutations ; les limites de la livraison précédente restent effectives jusque-là. Aucun nouveau déploiement.


## Lot 13.2 — raccordement local (29 septembre 2026)

Migration déclarée appliquée par PADES. Vue Objectifs consolidés ajoutée aux statistiques DG/Admin/RA, RPC rapport_objectifs_consolide, exports PDF/Excel sous JWT utilisateur, filtres et deux taux conformes au contrat. TypeScript, ESLint et tests simulés modèle/API validés. Pas de recette connectée ni publication dans cette intervention.


## Lot 14 — refonte locale après retour PADES

Rapports collaborateurs/agences/société distincts et calendaires (jour/mois/année). Un taux ; Total ; colonnes collecte uniquement collaborateurs SMART. Nouvelle RPC `rapport_objectifs_periode` requise (contrat v2), proposition SQL non appliquée dans docs/lot14. Droits et unicité des écritures à revoir côté backend pour coexistence jour/mois/année. Ne pas publier le front avant migration et recette ; production reste au Lot 13.2 (6629da2).


## Reprise du 29 septembre — contrat final Lots 14/15

Raccordement local au contrat final (global, jour_date, mois/annee, nouvelle masse). Backend déclaré déployé par PADES ; frontend non publié. Voir `docs/sig/PERCOM-LOTS14-15-RACCORDEMENT-2026-09-29.md` dans le dossier PADES. Les propositions SQL antérieures restent historiques et ne doivent pas être appliquées.


## Lot 16 — reprise backend par Codex (30 septembre 2026)

Claude n’étant plus disponible, Codex reprend la finalisation. Le complément local `supabase/migrations/202609300005_objectifs_modeles_finalisation.sql` conserve `admin_muter_membre_equipe`, protège les changements directs d’agence, ajoute file de reprise, aperçu et renouvellement `service_role`. Il remplace la proposition 16.3b avec `admin_muter_agent`.

Statut au 30 septembre 2026 : PADES déclare les cinq migrations appliquées et la tâche `/api/cron/objectifs-modeles` visible dans Vercel. Le frontend des modèles est raccordé localement pour Admin, Responsable d’agence et DG dans `components/ObjectiveModels.tsx`. Build de production, TypeScript et ESLint réussis ; recette métier connectée et publication de cette nouvelle interface restent à effectuer.


## Récupération des sessions Supabase invalides — 6 octobre 2026

Le navigateur peut conserver un jeton de renouvellement déjà révoqué, notamment après une déconnexion, une rotation de session ou un ancien état local. Le client central `lib/supabase.ts` reconnaît désormais les erreurs de session/refresh, supprime uniquement les cookies et stockages du projet Supabase PERCOM, puis les écrans authentifiés effectuent un rechargement complet vers `/login`. Les déconnexions et les récupérations de jeton des exports/routes admin utilisent le même nettoyage. TypeScript, lint ciblé et build Next.js réussis ; aucune recette avec jeton réellement révoqué ni publication constatée à cette étape.


## Administration des fiches — 6 octobre 2026

L’espace Administration contient désormais une rubrique `Fiches`. Elle réutilise la file réseau serveur avec filtres période/agence/équipe/collaborateur, statuts, pagination et tri décroissant, puis ouvre le détail dans le panneau latéral existant. Export PDF/Excel de la fiche, validation, demande de correction et régularisation restent raccordés aux contrats actuels. Création pour autrui, édition complète et annulation/suppression sont affichées comme indisponibles tant que les RPC atomiques, auditées et cohérentes avec les agrégats ne sont pas déployées. TypeScript, ESLint ciblé et build réussis ; aucune recette authentifiée ni publication constatée.


## Mutation des rôles et rattachements Admin — 6 octobre 2026

Les migrations `supabase/migrations/202610060001_admin_muter_role.sql` et `202610060002_admin_structures.sql` fournissent la mutation atomique du rôle/agence/équipe et six RPC auditées pour créer/éditer agences, équipes et zones. La mutation utilisateur protège l’admin appelant et le dernier admin actif, recalcule le référent sortant, nettoie les zones incompatibles et maintient les objectifs automatiques du Lot 16. L’interface Utilisateurs contient « Rôle et rattachement » ; les formulaires de structure n’écrivent plus directement dans les tables. PADES déclare les deux migrations exécutées ; le diagnostic confirme leur installation et leurs droits, sans constituer une recette fonctionnelle.

Le contrat OpenAPI de la base PERCOM a été lu sans données métier et confirme les colonnes/signatures visées. `docs/admin/admin-crud-preflight.sql` collecte en lecture seule les contraintes, triggers, policies et corps de fonctions nécessaires avant d’implémenter les suppressions et les corrections financières des fiches. TypeScript, ESLint ciblé, test des routes Admin et build réussis ; Playwright absent pour le test navigateur. Migration, recette connectée et publication restent à faire.

Une tentative de `202610060001` sur une autre base a échoué à la déclaration du type `public.agents`, avant toute création ou écriture. Les migrations `001` et `002` commencent désormais par une empreinte PERCOM en lecture seule et refusent une mauvaise base avec `BASE_INCORRECTE`. Toujours sélectionner explicitement le projet `kuussvvtjjajvasfksnj` avant leur exécution.

Première exécution de `202610060001` : le bloc préflight `to_regclass` a renvoyé un faux négatif avant toute écriture. Les sept relations ont ensuite été confirmées directement via le contrat REST/OpenAPI du projet PERCOM (réponses HTTP 200). Le bloc a été retiré ; réexécuter la version courante du fichier.

## Invariants Admin issus du diagnostic — 6 octobre 2026

Le diagnostic complet a trouvé deux blocages antérieurs : la RPC de suspension écrivait `suspendu` alors que `agents_statut_check` impose `bloque`, et les fonctions du Lot 16 écrivent `objectifs.statut_objectif='supprime'` alors que la contrainte actuelle le refusait. La migration locale `202610060003_admin_invariants.sql` corrige les deux contrats sans modifier les données existantes. Elle reste à exécuter sur PERCOM puis à recetter avant les tests de suspension et de mutation avec objectifs automatiques.

Les suppressions physiques ne doivent pas être raccordées en l'état : le diagnostic confirme des cascades depuis agences/utilisateurs et la suppression d'une équipe mettrait à NULL le rattachement historique des fiches. La suite doit privilégier archivage/désactivation et annulation tracée des fiches.

PADES déclare `202610060003_admin_invariants.sql` exécutée. La migration `202610060004_admin_archivage_structures.sql` ajoute l'archivage audité des équipes et zones, bloque les rattachements vers une structure inactive et retire l'ancien DELETE d'équipe aux sessions authentifiées. Le front affiche l'état, exige un motif et propose Archiver/Réactiver. PADES déclare également `004` exécutée ; la recette connectée reste à faire.

PADES déclare `202610060005_admin_fiches.sql` exécutée. Elle complète la gestion des fiches : création/édition atomique, annulation logique, contrepassation des régularisations, journal et blocage du DELETE physique. Le frontend contient le formulaire complet, les filtres Annulées et l'historique de contrepassation. La recette connectée et la publication restent à faire.

## Archivage des utilisateurs — 6 octobre 2026

La migration locale `202610060006_admin_archivage_utilisateurs.sql` conserve le profil `agents`, les fiches et l'audit, puis coordonne cet archivage avec un soft delete Supabase Auth par la nouvelle route `/api/admin/archive-user`. Elle protège l'appelant et le dernier administrateur actif, retire un chef référent archivé, nettoie ses zones et interdit sa réactivation. L'état `en_cours/termine/erreur` permet de reprendre une synchronisation interrompue sans faux succès. Le hard delete Auth reste interdit : `agents.user_id` est en cascade.

L'interface Utilisateurs sépare désormais suspension réversible et archivage définitif, affiche les comptes archivés et permet de relancer un échec Auth. TypeScript, ESLint ciblé, test de réinitialisation, test de la nouvelle route et build de production (17 routes/pages) réussissent. `006` n'est pas encore déclarée exécutée ; recette authentifiée et publication restent à faire.

## Archivage des agences — 6 octobre 2026

La migration locale `202610060007_admin_archivage_agences.sql`, à appliquer après `006`, remplace l'ancienne bascule d'agence sans motif. L'archivage devient audité et refuse toute agence qui conserve des comptes non archivés, équipes ou zones actives, objectifs ouverts ou modèles actifs. La signature historique à deux arguments est retirée aux sessions authentifiées. Le même lot permet d'archiver une équipe dont les seuls membres encore liés sont déjà archivés. L'interface Agence utilise désormais le panneau commun avec motif obligatoire. TypeScript, ESLint, tests de routes et build final réussissent. `007`, recette connectée et publication restent à faire.

## Fermeture RLS des sessions inactives — 6 octobre 2026

Le diagnostic confirme que plusieurs policies historiques acceptent toute session avec `auth.uid()` non nul. Comme un JWT peut survivre jusqu'à expiration après un soft delete, la migration locale `202610060008_sessions_inactives_rls.sql` ajoute une policy restrictive à toutes les tables publiques déjà sous RLS. Toute opération `authenticated` exige alors un profil PERCOM actif, au statut `actif` et non archivé, en plus des droits métier existants. `008` dépend de `006`. Elle n'est pas déclarée exécutée ; la recette doit tester l'ancien JWT d'un compte suspendu puis archivé.
