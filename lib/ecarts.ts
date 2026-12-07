// Écarts d'une fiche (fiche v2) : le manquant caisse et le surplus sont SAISIS par l'agent.
// Repli sur SMART − caisse lorsque les montants saisis ne sont pas chargés (anciennes requêtes,
// historique) : le résultat est alors identique à l'ancien calcul. Les deux écarts peuvent
// coexister sur une même fiche ; les restants se suivent PAR TYPE (comme côté serveur).
export interface FicheAvecEcart {
  montant_smart?: number | null
  montant_mobilise?: number | null
  montant_caisse?: number | null
  montant_rapporte?: number | null
  montant_regularise?: number | null
  montant_manquant?: number | null
  montant_surplus?: number | null
  montant_regularise_manquant?: number | null
  montant_regularise_surplus?: number | null
}

/** Colonnes à charger pour calculer les écarts d'une fiche. */
export const COLONNES_ECART = 'montant_smart,montant_mobilise,montant_caisse,montant_rapporte,montant_regularise,montant_manquant,montant_surplus,montant_regularise_manquant,montant_regularise_surplus'

function difference(fiche: FicheAvecEcart) {
  const smart = Number(fiche.montant_smart ?? fiche.montant_mobilise ?? 0)
  const caisse = Number(fiche.montant_caisse ?? fiche.montant_rapporte ?? 0)
  return smart - caisse
}

export function getManquant(fiche?: FicheAvecEcart | null) {
  if (!fiche) return 0
  return fiche.montant_manquant != null ? Number(fiche.montant_manquant) : Math.max(difference(fiche), 0)
}

export function getSurplus(fiche?: FicheAvecEcart | null) {
  if (!fiche) return 0
  return fiche.montant_surplus != null ? Number(fiche.montant_surplus) : Math.max(-difference(fiche), 0)
}

// Régularisé par type ; sans les colonnes par type, tout le régularisé va au seul écart présent.
function regularise(fiche: FicheAvecEcart) {
  const total = Number(fiche.montant_regularise ?? 0)
  const surplusSeul = getSurplus(fiche) > 0 && getManquant(fiche) === 0
  return {
    manquant: fiche.montant_regularise_manquant != null ? Number(fiche.montant_regularise_manquant) : surplusSeul ? 0 : total,
    surplus: fiche.montant_regularise_surplus != null ? Number(fiche.montant_regularise_surplus) : surplusSeul ? total : 0,
  }
}

export function getRestantManquant(fiche?: FicheAvecEcart | null) {
  if (!fiche) return 0
  return Math.max(0, getManquant(fiche) - regularise(fiche).manquant)
}

export function getRestantSurplus(fiche?: FicheAvecEcart | null) {
  if (!fiche) return 0
  return Math.max(0, getSurplus(fiche) - regularise(fiche).surplus)
}

/** La fiche porte au moins un écart (manquant ou surplus). */
export function hasEcart(fiche?: FicheAvecEcart | null) {
  return getManquant(fiche) > 0 || getSurplus(fiche) > 0
}

/** Écart net = manquant − surplus (identique à SMART − caisse pour l'historique). */
export function getEcart(fiche?: FicheAvecEcart | null) {
  if (!fiche) return 0
  return getManquant(fiche) - getSurplus(fiche)
}

/** Restant total à régulariser (manquant restant + surplus restant). */
export function getRestant(fiche?: FicheAvecEcart | null) {
  return getRestantManquant(fiche) + getRestantSurplus(fiche)
}

export type TypeEcart = 'manquant' | 'surplus'
export interface LigneEcart { type: TypeEcart; montant: number; regularise: number; restant: number }

/** Écarts d'une fiche, un élément par type présent (une fiche mixte donne deux lignes). */
export function lignesEcart(fiche?: FicheAvecEcart | null): LigneEcart[] {
  if (!fiche) return []
  const lignes: LigneEcart[] = []
  const manquant = getManquant(fiche), surplus = getSurplus(fiche)
  if (manquant > 0) {
    const restant = getRestantManquant(fiche)
    lignes.push({ type: 'manquant', montant: manquant, regularise: Math.max(0, manquant - restant), restant })
  }
  if (surplus > 0) {
    const restant = getRestantSurplus(fiche)
    lignes.push({ type: 'surplus', montant: surplus, regularise: Math.max(0, surplus - restant), restant })
  }
  return lignes
}
