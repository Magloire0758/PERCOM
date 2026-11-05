'use client';
import { useEffect, useRef, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { assertRpc } from '@/lib/agent-reporting';
import { getRestant, type FicheAvecEcart } from '@/lib/ecarts';
import RegularisationModal from './RegularisationModal';
import AdminFicheEditor from './AdminFicheEditor';
import { networkButton as button, networkPanel as panel, networkInput as input } from './network-ui';
type Fiche = FicheAvecEcart & {
    id: string;
    agent_id: string;
    date: string;
    statut_validation: string;
    montant_regularise: number | null;
    motif_annulation?: string | null;
};
export default function AdminFicheActions({ id, onDone }: {
    id: string;
    onDone: () => void;
}) {
    const [fiche, setFiche] = useState<Fiche | null>(null), [comment, setComment] = useState(''), [action, setAction] = useState('valider'), [error, setError] = useState(''), [busy, setBusy] = useState(false), [regul, setRegul] = useState(false), [editing, setEditing] = useState(false), [cancelReason, setCancelReason] = useState(''), [reverse, setReverse] = useState(false), [requiresReverse, setRequiresReverse] = useState(false), [version, setVersion] = useState(0);
    const lock = useRef(false);
    useEffect(() => { let live = true; async function load() { const r = await supabase.from('fiches_journalieres').select('id,agent_id,date,statut_validation,montant_smart,montant_mobilise,montant_caisse,montant_rapporte,montant_regularise,motif_annulation').eq('id', id).single(); if (!live)
        return; if (r.error)
        setError('Actions indisponibles.');
    else {
        setFiche(r.data);
        setError('');
    } } void load(); return () => { live = false; }; }, [id, version]);
    const done = () => { setRegul(false); setEditing(false); setVersion(v => v + 1); onDone(); };
    async function submit() { if (lock.current)
        return; lock.current = true; setBusy(true); setError(''); try {
        const r = await supabase.rpc('traiter_validation_fiche', { p_fiche_id: id, p_action: action, p_commentaire: comment.trim() || null });
        assertRpc(r.data, r.error);
        done();
    }
    catch (e) {
        setError(e instanceof Error ? e.message : 'Décision refusée.');
    }
    finally {
        lock.current = false;
        setBusy(false);
    } }
    async function cancel() { if (lock.current || !fiche) return; lock.current = true; setBusy(true); setError(''); try {
        const r = await supabase.rpc('admin_annuler_fiche', { p_fiche_id: id, p_motif: cancelReason.trim(), p_contrepasser_regularisations: reverse });
        if (r.data?.requiert_contrepassation) setRequiresReverse(true);
        assertRpc(r.data, r.error); setCancelReason(''); setReverse(false); setRequiresReverse(false); done();
    } catch (reason) { setError(reason instanceof Error ? reason.message : 'Annulation refusée.'); }
    finally { lock.current = false; setBusy(false); } }
    if (editing) return <AdminFicheEditor ficheId={id} onCancel={() => setEditing(false)} onSuccess={done}/>;
    const annulled = fiche?.statut_validation === 'annulee';
    // Une fiche validée SANS régularisation peut être ré-ouverte pour correction :
    // l'enregistrement la repasse « en attente », à re-valider ensuite. Les fiches
    // annulées ou portant une régularisation restent protégées (passer par l'annulation).
    const editable = fiche && fiche.statut_validation !== 'annulee' && Number(fiche.montant_regularise || 0) === 0;
    return <section className={panel + ' space-y-4'}><div><h3 className="font-bold">Actions administratives</h3><p className="mt-1 text-xs text-slate-500">Les corrections et annulations sont enregistrées dans le journal administratif.</p></div>{error && <p role="alert" className="text-red-700">{error}</p>}{fiche && <>{annulled ? <div className="rounded-xl bg-slate-100 p-4 text-sm"><p className="font-semibold">Cette fiche est annulée et conservée uniquement pour l’historique.</p>{fiche.motif_annulation && <p className="mt-2 text-slate-600">Motif : {fiche.motif_annulation}</p>}</div> : <>{editable && <div className="space-y-1"><button className={button} disabled={busy} onClick={() => setEditing(true)}>Modifier la fiche complète</button>{fiche.statut_validation === 'validee' && <p className="text-xs text-amber-700">Modifier une fiche validée la repasse « en attente » : re-validez-la après correction.</p>}</div>}{fiche.statut_validation !== 'validee' && <><label className="block text-sm">Décision<select className={input} value={action} onChange={e => setAction(e.target.value)}><option value="valider">Valider</option>{fiche.statut_validation === 'en_attente' && <option value="demander_correction">Demander une correction</option>}</select></label><label className="block text-sm">Commentaire<textarea className={input} value={comment} onChange={e => setComment(e.target.value)}/></label><button className={button} disabled={busy || (action === 'demander_correction' && !comment.trim())} onClick={() => void submit()}>Confirmer la décision</button></>}{getRestant(fiche) > 0 && <button className={button} disabled={busy} onClick={() => setRegul(true)}>Régulariser l’écart restant</button>}{regul && <RegularisationModal fiche={fiche} onClose={() => setRegul(false)} onSuccess={done}/>}<div className="border-t pt-4"><h4 className="font-semibold text-red-800">Annuler la fiche</h4><p className="mt-1 text-xs text-slate-500">La fiche sort des calculs officiels mais reste consultable. Cette action ne peut pas être annulée.</p><label className="mt-3 block text-sm">Motif d’annulation<textarea className={input + ' min-h-20'} value={cancelReason} onChange={e => setCancelReason(e.target.value)}/></label>{(Number(fiche.montant_regularise || 0) > 0 || requiresReverse) && <label className="mt-3 flex items-start gap-2 text-sm"><input type="checkbox" checked={reverse} onChange={e => setReverse(e.target.checked)}/><span>Contrepasser les régularisations existantes dans la même opération.</span></label>}<button className={button + ' mt-3 text-red-700'} disabled={busy || cancelReason.trim().length < 5 || ((Number(fiche.montant_regularise || 0) > 0 || requiresReverse) && !reverse)} onClick={() => { if (window.confirm('Annuler définitivement cette fiche tout en conservant son historique ?')) void cancel(); }}>Annuler cette fiche</button></div></>}</>}</section>;
}
