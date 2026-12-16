# -*- coding: utf-8 -*-
"""
generate_data.py — génère les classeurs Excel fictifs pour les 3 environnements.

Usage : python scripts/generate_data.py

Déterministe : même code + même seeds => mêmes données (reproductibilité CI/CD).
Chaque classeur contient 4 feuilles : Ventes, Produits, Canaux, Calendrier.
Les 3 environnements partagent la même structure mais diffèrent par :
  - le volume de lignes de ventes (couverture des combinaisons jour×jeu×canal),
  - la graine aléatoire (=> chiffres différents par env, preuve que chaque
    environnement lit bien SA source).
"""
import os
import random
from datetime import date, timedelta

import openpyxl
from openpyxl.styles import Font, PatternFill
from openpyxl.utils import get_column_letter

# ---------------------------------------------------------------------------
# Paramètres
# ---------------------------------------------------------------------------
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_DIR = os.path.join(ROOT, "data")

DATE_DEBUT = date(2025, 1, 1)
DATE_FIN = date(2026, 11, 30)

# env -> (graine, taux de couverture des combinaisons)
ENVIRONNEMENTS = {
    "dev":     (seed := 101, 0.010),   # ~500 lignes
    "recette": (201, 0.100),           # ~5 000 lignes
    "prod":    (301, 0.995),           # ~50 000 lignes
}

PRODUITS = [
    # JeuID, Jeu, Categorie, AgeMin, PrixUnitaire, CoutUnitaire
    (1,  "Catan",            "Stratégie",  10, 39.90, 18.00),
    (2,  "Ticket to Ride",   "Famille",     8, 44.90, 21.00),
    (3,  "Dobble",           "Ambiance",    6, 14.90,  6.00),
    (4,  "Splendor",         "Stratégie",  10, 34.90, 16.00),
    (5,  "Pandémie",         "Coopératif",  8, 42.90, 19.00),
    (6,  "7 Wonders",        "Stratégie",  10, 49.90, 22.00),
    (7,  "Azul",             "Famille",     8, 39.90, 18.00),
    (8,  "Time's Up",        "Ambiance",   12, 24.90, 11.00),
    (9,  "Unlock!",          "Coopératif", 10, 29.90, 13.00),
    (10, "Concept",          "Ambiance",   10, 39.90, 17.00),
    (11, "Abyss",            "Expert",     14, 44.90, 20.00),
    (12, "Cyclades",         "Expert",     14, 54.90, 24.00),
]

CANAUX = [
    # CanalID, Canal, Type, Region
    (1, "Boutique en ligne",       "E-commerce",         "National"),
    (2, "Magasin Paris Centre",    "Magasin spécialisé", "Île-de-France"),
    (3, "Magasin Lyon Part-Dieu",  "Magasin spécialisé", "Auvergne-Rhône-Alpes"),
    (4, "Grande distribution",     "GMS",                "National"),
    (5, "Magasin jouets Lille",    "Magasin de jouets",  "Hauts-de-France"),
    (6, "Export Benelux",          "Export",             "International"),
]

MOIS_FR = ["janv.", "févr.", "mars", "avr.", "mai", "juin",
           "juil.", "août", "sept.", "oct.", "nov.", "déc."]
JOURS_FR = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]


# ---------------------------------------------------------------------------
# Génération
# ---------------------------------------------------------------------------
def calendrier():
    """Une ligne par jour de DATE_DEBUT à DATE_FIN (inclus)."""
    lignes = []
    d = DATE_DEBUT
    while d <= DATE_FIN:
        trimestre = "T" + str((d.month - 1) // 3 + 1)
        lignes.append([
            d, d.year, trimestre, d.month, MOIS_FR[d.month - 1],
            d.strftime("%Y-%m"), JOURS_FR[d.weekday()], d.weekday() + 1,
        ])
        d += timedelta(days=1)
    return lignes


def ventes(couverture, graine):
    """
    Ventes fictives : parcours déterministe de toutes les combinaisons
    (jour × jeu × canal) ; une combinaison est retenue selon `couverture`,
    la quantité suit une saisonnalité (pic fin d'année, creux été/rentrée).
    """
    rng = random.Random(graine)
    dates = calendrier()
    lignes = []
    for ligne_date in dates:
        d = ligne_date[0]
        for jeu in PRODUITS:
            for canal in CANAUX:
                if rng.random() >= couverture:
                    continue
                quantite = rng.randint(1, 12)
                if d.month >= 10:            # pic fêtes de fin d'année
                    quantite += 6
                elif d.month in (1, 7):      # janvier / juillet
                    quantite += 2
                lignes.append([d, jeu[0], canal[0], quantite])
    return lignes


def ecrire_classeur(env, lignes_ventes):
    chemin = os.path.join(DATA_DIR, env, "ventes.xlsx")
    os.makedirs(os.path.dirname(chemin), exist_ok=True)
    wb = openpyxl.Workbook()

    entete_fill = PatternFill("solid", fgColor="1F3864")
    entete_font = Font(color="FFFFFF", bold=True)

    def feuille(nom, entetes, lignes, formats=None):
        ws = wb.create_sheet(nom)
        ws.append(entetes)
        for cell in ws[1]:
            cell.fill = entete_fill
            cell.font = entete_font
        for ligne in lignes:
            ws.append(ligne)
        for i, largeur in enumerate(formats or [], start=1):
            colonne = get_column_letter(i)
            ws.column_dimensions[colonne].width = largeur
        if nom == "Ventes":
            for cell in ws["A"][1:]:
                cell.number_format = "yyyy-mm-dd"
        if nom == "Calendrier":
            for cell in ws["A"][1:]:
                cell.number_format = "yyyy-mm-dd"
        ws.freeze_panes = "A2"
        return ws

    feuille("Ventes", ["Date", "JeuID", "CanalID", "Quantité"], lignes_ventes,
            [12, 8, 9, 10])
    feuille("Produits", ["JeuID", "Jeu", "Categorie", "AgeMin",
                         "PrixUnitaire", "CoutUnitaire"], PRODUITS,
            [8, 18, 13, 9, 12, 12])
    feuille("Canaux", ["CanalID", "Canal", "Type", "Region"], CANAUX,
            [9, 23, 20, 22])
    feuille("Calendrier", ["Date", "Annee", "Trimestre", "MoisNumero", "Mois",
                           "AnneeMois", "JourSemaine", "JourSemaineNum"],
            calendrier(), [12, 8, 10, 12, 8, 10, 12, 15])

    del wb["Sheet"]
    wb.save(chemin)
    return chemin, len(lignes_ventes)


def ca_total(lignes_ventes):
    prix = {p[0]: p[4] for p in PRODUITS}
    return sum(qte * prix[jeu_id] for _, jeu_id, _, qte in lignes_ventes)


def main():
    print(f"Calendrier : {DATE_DEBUT} -> {DATE_FIN}")
    for env, (graine, couverture) in ENVIRONNEMENTS.items():
        lignes = ventes(couverture, graine)
        chemin, nb = ecrire_classeur(env, lignes)
        print(f"[{env:>7}] {nb:>6} lignes de ventes | "
              f"CA fictif = {ca_total(lignes):>12,.0f} EUR | {chemin}")


if __name__ == "__main__":
    main()
