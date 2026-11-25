#!/usr/bin/env python3
"""
Wave 9 batch template writer for healthcare industries
Generates personalized templates for each trade within healthcare industries
"""

import json
import sys

# Trade-specific customizations
TRADE_CUSTOMIZATIONS = {
    "healthcare_13.biotechnology_life_sciences.agricultural_biotechnology": {
        "industry_name": "agricultural biotechnology",
        "customers": "seed companies, breeders and growers",
        "deliverables": "crop traits, genetic events, field data",
        "work_noun": "trait programme",
        "work_verb": "develop",
        "process_detail": "greenhouse screening and field trials",
        "timeline": "field season to field season",
    },
    "healthcare_13.biotechnology_life_sciences.genetic_engineering": {
        "industry_name": "genetic engineering",
        "customers": "biotech companies, researchers",
        "deliverables": "engineered organisms, validated strains",
        "work_noun": "edit project",
        "work_verb": "engineer",
        "process_detail": "CRISPR or other editing design and validation",
        "timeline": "design to delivery",
    },
    "healthcare_13.biotechnology_life_sciences.genomics": {
        "industry_name": "genomics",
        "customers": "research teams, biobanks, pharmaceutical companies",
        "deliverables": "sequencing data, genomic analysis, datasets",
        "work_noun": "sequencing run",
        "work_verb": "sequence",
        "process_detail": "sample QC, library prep, sequencing and delivery",
        "timeline": "receipt to data delivery",
    },
    "healthcare_13.biotechnology_life_sciences.proteomics": {
        "industry_name": "proteomics",
        "customers": "research labs, pharma, biotech",
        "deliverables": "protein data, mass spec results, quantitation",
        "work_noun": "proteomics study",
        "work_verb": "analyze",
        "process_detail": "sample prep, mass spectrometry, data analysis",
        "timeline": "sample submission to report",
    },
    "healthcare_13.biotechnology_life_sciences.cell_therapy": {
        "industry_name": "cell therapy",
        "customers": "pharma companies, clinical labs",
        "deliverables": "engineered cell batches, documentation",
        "work_noun": "cell therapy batch",
        "work_verb": "manufacture",
        "process_detail": "cell isolation, expansion, engineering, quality control",
        "timeline": "manufacturing run",
    },
    "healthcare_13.biotechnology_life_sciences.gene_therapy": {
        "industry_name": "gene therapy",
        "customers": "biotech, pharma, clinical programs",
        "deliverables": "gene therapy vectors, production batches",
        "work_noun": "gene therapy campaign",
        "work_verb": "produce",
        "process_detail": "vector design, manufacturing, analytics",
        "timeline": "design to delivery",
    },
    "healthcare_13.biotechnology_life_sciences.biomanufacturing": {
        "industry_name": "biomanufacturing",
        "customers": "biotech, pharma, chemical manufacturers",
        "deliverables": "biologically produced compounds, scale-up data",
        "work_noun": "biomanufacturing run",
        "work_verb": "produce",
        "process_detail": "process optimization, scale-up, batch production",
        "timeline": "process to delivery",
    },
    "healthcare_13.biotechnology_life_sciences.bioinformatics": {
        "industry_name": "bioinformatics",
        "customers": "research labs, biotech, pharma, hospitals",
        "deliverables": "data analysis, computational results, pipelines",
        "work_noun": "analysis project",
        "work_verb": "analyze",
        "process_detail": "sequence analysis, statistical modeling, visualization",
        "timeline": "data receipt to report",
    },
    "healthcare_13.biotechnology_life_sciences.synthetic_biology": {
        "industry_name": "synthetic biology",
        "customers": "biotech designers, manufacturers",
        "deliverables": "designed organisms, circuit documentation",
        "work_noun": "design project",
        "work_verb": "design",
        "process_detail": "genetic circuit design, construction, testing",
        "timeline": "concept to prototype",
    },
}

print("Trade-specific customizations configured")
print(f"Total trades: {len(TRADE_CUSTOMIZATIONS)}")
for trade_code, details in TRADE_CUSTOMIZATIONS.items():
    print(f"  - {trade_code.split('.')[-1]}: {details['industry_name']}")
