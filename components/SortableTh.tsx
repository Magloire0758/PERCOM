'use client'
import { useState } from 'react'
import { ChevronDown, ChevronUp } from 'lucide-react'

// Retours RI (Lot R3) : tri croissant / décroissant au clic sur le titre d'une colonne.
export type Tri<K extends string> = { cle: K; ordre: 'asc' | 'desc' } | null

export function useTri<K extends string>(initial: Tri<K> = null) {
  const [tri, setTri] = useState<Tri<K>>(initial)
  const basculer = (cle: K) => setTri(t => t && t.cle === cle ? { cle, ordre: t.ordre === 'asc' ? 'desc' : 'asc' } : { cle, ordre: 'asc' })
  return { tri, basculer, setTri }
}

const collator = new Intl.Collator('fr', { sensitivity: 'base', numeric: true })

/** Tri stable ; valeurs vides toujours en fin de liste. Sans tri actif, l'ordre d'origine est conservé. */
export function trier<T, K extends string>(rows: T[], tri: Tri<K>, valeur: (row: T, cle: K) => string | number | null | undefined): T[] {
  if (!tri) return rows
  const sens = tri.ordre === 'asc' ? 1 : -1
  return rows.map((row, i) => ({ row, i, v: valeur(row, tri.cle) })).sort((a, b) => {
    const va = a.v, vb = b.v
    const videA = va === null || va === undefined || va === '', videB = vb === null || vb === undefined || vb === ''
    if (videA || videB) return videA === videB ? a.i - b.i : videA ? 1 : -1
    const c = typeof va === 'number' && typeof vb === 'number' ? va - vb : collator.compare(String(va), String(vb))
    return c === 0 ? a.i - b.i : c * sens
  }).map(x => x.row)
}

export function SortTh<K extends string>({ label, cle, tri, onTri, align = 'left', className = '', title }: {
  label: string; cle: K; tri: Tri<K>; onTri: (cle: K) => void; align?: 'left' | 'right'; className?: string; title?: string
}) {
  const actif = tri?.cle === cle ? tri.ordre : null
  return <th scope="col" aria-sort={actif === 'asc' ? 'ascending' : actif === 'desc' ? 'descending' : 'none'}
    className={'whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500 ' + (align === 'right' ? 'text-right ' : '') + className}>
    <button type="button" onClick={() => onTri(cle)} title={title || `Trier par ${label.toLowerCase()}`}
      className={'inline-flex items-center gap-1 hover:text-slate-900 ' + (align === 'right' ? 'flex-row-reverse' : '') + (actif ? ' text-slate-900' : '')}>
      <span>{label}</span>
      <span className="flex flex-col leading-none" aria-hidden="true">
        <ChevronUp size={11} strokeWidth={3} className={actif === 'asc' ? 'text-blue-700' : 'text-slate-300'} />
        <ChevronDown size={11} strokeWidth={3} className={'-mt-1 ' + (actif === 'desc' ? 'text-blue-700' : 'text-slate-300')} />
      </span>
    </button>
  </th>
}
