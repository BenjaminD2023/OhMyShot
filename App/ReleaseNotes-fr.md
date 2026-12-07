# Release notes

## [Unreleased]

## [0.8.0] - 2026-12-08

### Prise en charge de macOS 15 Sequoia et outils enrichis

- **Compatible avec macOS 15 Sequoia.** OhMyShot fonctionne désormais dès macOS 15 avec des solutions natives adaptées pour Liquid Glass, la capture, l’OCR, la traduction et la vidéo.
- **Plus d’outils dans Tout-en-un.** Annoter, Retardateur, Traduire et Pipette sont désormais intégrés directement aux barres de Tout-en-un, tout en conservant `⌘E` pour ouvrir l’éditeur complet.
- **Raccourcis par double appui sur une touche modificatrice.** Associez n’importe quel raccourci à un double appui rapide sur Commande (`⌘⌘`), Option (`⌥⌥`), Contrôle (`⌃⌃`) ou Majuscule (`⇧⇧`).

### Lecture vidéo, Inspecteur et filtres de couleur

- **Inspecteur vidéo et filtres de couleur non destructifs.** Appuyez sur `⌘I` dans la fenêtre d’enregistrement ou dans Studio pour afficher un inspecteur façon QuickTime (lecture en direct, formats, débit, IPS et pistes). Ajustez luminosité, contraste, saturation, teinte et 14 filtres GPU sur vos captures, enregistrements, GIF et projets Studio.
- **Lecteur vidéo épuré pour les fichiers externes.** L’ouverture d’une vidéo externe depuis le Finder utilise désormais un mode lecteur dédié, sans outils de montage ni alerte d’enregistrement à la fermeture.
- **Masquage automatique d’Accès rapide sur le bord.** Repliez les cartes contre le bord de l’écran et faites-les réapparaître au survol.

### Capture par défilement horizontal fiabilisée et finitions

- **Défilement horizontal précis.** Correction des chevauchements, de la compression du texte, des décrochages et des lignes effacées lors de défilements horizontaux complexes : texte sous-pixel, défilement lent au trackpad, barres fixes haut/bas, panneaux latéraux figés, tableaux quadrillés et vues Kanban répétitives.
- **Finitions d’interface et soutien Open Collective.** Amélioration des panneaux Repères et grille, Créer un GIF, Taille de l’image, Collage et filigrane, et ajout d’une invitation discrète à soutenir le projet sur Open Collective après une utilisation régulière, ainsi que des liens permanents dans la barre des menus et Réglages › À propos.

## [0.7.1] - 2026-12-07

### Des packs de modèles à jour

- **Un pack de modèles plus récent est signalé une fois.** Quand OhMyShot propose une version plus récente d’un pack de modèles que vous avez, comme Tableaux et graphiques avec PaddleOCR-VL-1.8, il le signale une fois et garde « Mettre à jour “Tableaux et graphiques”… » en haut du menu de la barre des menus jusqu’à l’installation de la mise à jour. Mettre à jour ouvre Réglages › Texte et lance le téléchargement ; rien n’est téléchargé sans vous le demander, et la version que vous avez continue de fonctionner en attendant.

## [0.7.0] - 2026-12-07

### Le texte des pages photographiées

- **Les pages photographiées se lisent dans l’ordre.** Une page photographiée en biais, tournée ou courbée est redressée puis relue : Capturer du texte, la fenêtre OCR et le raccourci Reconnaître le texte d’une image rendent ses lignes dans l’ordre de lecture, avec ses tableaux et ses formules à leur place. Les captures d’écran sont lues exactement comme avant.
- **Plus de tableaux et de graphiques reconnus.** Tableaux et graphiques lit désormais avec PaddleOCR-VL-1.8. Les graphiques ne sont plus écartés à cause d’un en-tête inventé par le modèle, et les tableaux des photos floues sont vérifiés chiffre par chiffre. Si vous avez le paquet, mettez-le à jour dans Réglages › Texte ; d’ici là, la version installée continue de fonctionner.

### Des captures à votre façon

- **Des cartes d’Accès rapide à la taille et à la place voulues.** Faites glisser le bord intérieur d’une carte pour élargir ou rétrécir la colonne, ou maintenez Option en faisant glisser pour la placer n’importe où à l’écran. Restaurer dans l’Historique des captures retrouve aussi la zone de la capture pour Capturer la zone précédente.
- **Laissez de côté ce que vous ne voulez pas.** Masquez la barre des menus ou le Dock dans les captures et les enregistrements, choisissez et ordonnez les tuiles du panneau de la barre des menus, supprimez les captures aussitôt au lieu de les placer dans la corbeille, et laissez Capturer une zone s’ouvrir comme vous l’avez laissée. Enregistrer dans se trouve maintenant dans Réglages › Général.

### Des captures plus stables

- **Les espaces suivis, les fenêtres recouvertes nettes.** Après un changement d’espace ou la sortie d’une app en plein écran, le calque de capture s’affiche sur le bon écran et Accès rapide reste sur le sien. Tout-en-un trace en pointillés les parties d’une fenêtre que d’autres recouvrent, au lieu de les flouter.

## [0.6.2] - 2026-12-03

### Débordement de l’Accès rapide repensé

- **Une pile repliée lisible d’un coup d’œil.** Les captures au-delà des cinq cartes se replient désormais derrière la carte du haut, dont dépassent les bords des autres avec un compteur `+N` au-dessus, au lieu d’un petit badge éloigné des cartes. Laissez le pointeur un instant sur la carte du haut ou sur le compteur et **Autres captures** s’ouvre à côté de la colonne, sans masquer aucune carte. Chaque ligne affiche l’image, l’heure de la capture (avec la date si elle n’est pas d’aujourd’hui) et sa taille ou la durée de l’enregistrement ; les lignes s’éclairent au survol et ont leur propre bouton de fermeture.
- **S’ouvre quand vous le voulez, se ferme quand vous passez à autre chose.** Survoler la pile en passant n’ouvre plus la liste. Elle se ferme peu après que le pointeur l’a quittée, au clic ailleurs (y compris dans d’autres apps) ou avec `Échap`, qui ferme la liste avant de rendre le clavier à l’app au premier plan. Une carte qui se replie rétrécit dans la pile pendant que le compteur rebondit légèrement, et une carte rappelée redescend de la pile dans la colonne.

### Des raccourcis visibles, des échecs expliqués

- **Capturer, annoter et dessiner plus clairement.** Les boutons libellés de la superposition de capture affichent leur raccourci au survol ; Enregistrer l’écran, Annoter une zone, Capturer du texte et Capture défilante indiquent leur mode avec « ? Touches · Échap Annuler » ; et les touches indisponibles ou les captures échouées s’expliquent à côté du pointeur au lieu d’un simple bip. Avec Clics traversants activé, Dessiner à l’écran et Repères et grille indiquent que les clics et les touches vont aux apps jusqu’à ce que vous choisissiez de nouveau un outil. Les échecs de copie, d’enregistrement, d’épinglage, d’impression, de partage et de téléversement sont expliqués en toutes lettres.
- **Finitions de Capturer du texte et Traduire une zone.** Le zoom fonctionne de nouveau (`⌘0` pour ajuster, `⌘1` pour la taille réelle), une clé d’API cloud qui n’a pas encore réussi son test indique qu’elle n’est pas encore enregistrée, « Ouvrir dans un panneau » devient « Ouvrir dans une fenêtre », la confirmation de copie apparaît sur la ligne copiée, les cellules des tableaux se modifient d’un double-clic et affichent un avis de modification avec Revenir (`⌘Z` l’annule), et le message affiché quand rien n’est trouvé n’est plus tronqué.

### Les mêmes touches sur les cartes, l’Historique, les épingles et Studio

- **Des commandes cohérentes partout.** `⌘O` ouvre avec l’app par défaut et `⌘E` dans l’éditeur sur les cartes de l’Accès rapide, l’Historique des captures et les épingles, et Enregistrer sous est `⇧⌘S` partout. Dans l’Historique, `⇧⌘S`, `⇧⌘P` et `⌘E` fonctionnent désormais, et son menu contextuel reprend les icônes et l’ordre de la carte. Les épingles pivotent avec `⌘L`/`⌘R`, et leur sous-menu Transformer correspond à celui de la carte. Dessiner à l’écran a sa propre icône, le menu principal gagne Masquer les autres, Tout afficher et Tout ramener au premier plan, une adresse de miroir personnalisée n’affiche plus d’erreur pendant la saisie, et les raccourcis sans rien sur quoi agir expliquent pourquoi.
- **Studio et enregistrement plus fiables.** Ajouter une vitesse s’applique à la plage sélectionnée ; Couper et Garder uniquement sont indisponibles, avec la raison, quand ils ne laisseraient rien de la vidéo ; les boutons de zoom de la timeline deviennent − et + ; la barre de sélection se place sur la règle au lieu de masquer la barre de zoom ; Revenir à l’original n’a plus l’option destructive comme bouton par défaut ; et une caméra qui remplit le cadre affiche un conseil, avec la bulle à un clic dans la barre des menus. Les termes et la ponctuation du chinois simplifié et traditionnel sont unifiés, et l’anglais, l’espagnol et le français gagnent leurs formes au singulier.

## [0.6.1] - 2026-12-02

### Capture et enregistrement des fenêtres Liquid Glass

- **Réfraction Liquid Glass fidèle en capture et en enregistrement.** Correction du rendu gris opaque des fenêtres Liquid Glass translucides (comme WallpaperMachine en mode Liquid Glass 100 %) sur macOS 27. Les fenêtres visibles sur un seul écran sont désormais capturées avec une liste d’autorisation limitée au fond d’écran sous la couche des icônes du bureau, préservant les coins arrondis et les ombres natives en capture tout en excluant icônes, widgets, barre des menus, fenêtres enfants, applications sous-jacentes et fenêtres lancées par la suite.
- **Suivi et cycle de vie d’enregistrement plus fiables.** Les enregistrements de fenêtre suivent les déplacements et redimensionnements via les coordonnées Quartz sans saturer ScreenCaptureKit, poursuivent l’enregistrement pendant un glissement ou une réduction dans le Dock (en rétablissant la réfraction du fond d’écran au retour), conservent la dernière image fixe confirmée lors des reconfigurations et finalisent proprement la vidéo si la fenêtre cible se ferme ou échoue de manière répétée.

### Débordement de l’Accès rapide et finitions des Repères

- **Sélecteur de débordement au survol dans Accès rapide.** Survoler le badge `+N` dans Accès rapide ouvre désormais un sélecteur pour consulter, utiliser ou restaurer les captures au-delà des cinq cartes visibles, tout en préservant l’ordre chronologique, les comptes à rebours et maintiens, la transition Coup d’œil et le focus clavier après suppression.
- **Corrections de la fenêtre contextuelle et des interactions Repères et mise en page.** Maintien de la fenêtre contextuelle dans les limites de l’écran avec redimensionnement propre lorsqu’elle est ouverte, placement des barres d’outils sur le bon écran, coordination de la saisie entre Repères et dessin à l’écran, reprise propre après le mode clic traversant, champs de texte en ligne vides à l’ouverture et suppression des demandes d’autorisation superflues pendant le dessin.

## [0.6.0] - 2026-12-01

### Repères et grilles, raccourcis personnalisés illimités et Tout-en-un plus intelligent

- **Superposition en direct Repères et mise en page.** Placez des repères horizontaux, verticaux et en croix ainsi que des grilles sur n’importe quel écran, avec magnétisme sur la grille, affichage des coordonnées et espacements en `pt`/`px`, mode clic traversant (`T`) et prise en charge de Raccourcis, du schéma URL (`screen-guides`) et de Raycast.
- **Raccourcis de capture personnalisés illimités.** Créez autant de préréglages que souhaité dans Réglages › Raccourcis : chacun hérite des réglages globaux tout en remplaçant le mode de capture, les actions après capture, le pointeur, le gel d’écran, la géométrie de sélection (libre, ratio ou taille fixe en pixels), la loupe et le format/qualité de sortie, avec lancement par URL ou Raycast.
- **Instantanés natifs de fenêtres et sélection sensible à la transparence dans Tout-en-un.** Tout-en-un distingue automatiquement le glisser de zone du clic sur une fenêtre, précharge des instantanés natifs avec aperçus composites, utilise une détection tenant compte du canal alpha pour les fenêtres profilées et pop-ups, et améliore le retour du plein écran ainsi que Coup d’œil du Finder.

### Masquage vidéo temporisé dans Studio et OCR nettement plus rapide

- **Masques de masquage temporisés dans Studio.** Masquez les zones sensibles sur des intervalles précis de la timeline dans Studio, avec réglage de visibilité du curseur et confidentialité renforcée lors de l’enregistrement.
- **Mode manuscrit VLM borné et outils MathML/Formules.** Reconnaissez l’écriture manuscrite avec le mode VLM borné, profitez de la prise en charge MathML dans le panneau OCR et lancez Capturer une formule depuis Raycast ou Raccourcis.
- **Processus OCR maintenus à chaud pour des lectures enchaînées bien plus rapides.** Les processus auxiliaires du lecteur de texte restent désormais à chaud dans un pool borné (avec isolation stricte du VLM et libération automatique en cas de pression mémoire, mise en veille ou changement de pack) au lieu de recharger les modèles Core ML/MLX à chaque capture ; Capturer une formule préchauffe dès la sélection, Vision évite les préchauffages redondants et les sessions de traduction restent brièvement prêtes entre deux traductions consécutives.

### Durcissement global et fiabilité accrue

- **Audit complet des sous-systèmes et glisser-déposer sans doublon.** Renforcement du cloud et du partage, du rendu atomique des annotations, de l’assemblage du défilement, de la sélection de fenêtres, d’Accès rapide, de l’Historique, des épingles, des Réglages, de la barre des menus et de l’extension Partager, avec préparation hors thread principal des enregistrements et fichiers inchangés pour éliminer les copies en double.

## [0.5.1] - 2026-11-28

### Sécurité renforcée et éditions plus sûres

- **ShareX, paquets Studio et réglages cloud sécurisés.** Blocage des entités XML externes (XXE) et des index regex négatifs dans les modèles ShareX, refus des liens symboliques et noms réservés dans les paquets `.omsstudio`, validation des régions Amazon S3 et des adresses cloud personnalisées, et exigence explicite d’un mot de passe pour WebDAV.
- **Fermeture, suppression et relance protégées.** L’éditeur valide automatiquement les textes en cours et les recadrages non appliqués avant de copier, enregistrer ou fermer ; abandonner un enregistrement en cours demande confirmation ; et la relance attend la confirmation de fermeture afin d’éviter deux instances si l’enregistrement est annulé.

### Annotation, enregistrement et Studio plus fluides

- **Raccourcis de copie clairs et rendu corrigé.** `⌘C` dans l’éditeur copie toujours la capture rendue, tandis que `⌥⌘C` (« Copier les annotations ») copie les marques entre fenêtres. Correction de l’atténuation Projecteur sur les masquages flous/pixelisés, de la pipette sur les pixels semi-transparents, du double-clic bloqué derrière les marques opaques et du plafonnement dans Taille de l’image.
- **Capture, enregistrement et Studio plus fiables.** Correction du changement de fenêtre multi-écran, de la restauration des icônes du bureau, de l’annulation du Replay au démarrage, de l’ordre de pause caméra, du plafond GIF à 50 ips avec protection contre les exports concurrents, de la barre compacte de Studio et de la protection contre les coupes vidant entièrement la vidéo.

### OCR, Historique, épingles, export et mises à jour améliorés

- **OCR plus fidèle et partage multi-images.** Le formatage des formules ne modifie plus les montants en prose (comme `$5 to $10`), les tableaux Markdown/HTML suppriment les retours chariot, les lignes de hauteur nulle ne cassent plus la mise en page traduite et le partage de plusieurs images vers Reconnaître le texte ouvre des fenêtres OCR en cascade.
- **Historique, Accès rapide, épingles, export et mises à jour.** Pile LIFO d’annulation pour plusieurs mises à la Corbeille consécutives et synchronisation de la sélection lors du filtrage ; correction des décalages en haut d’écran et de Coup d’œil dans Accès rapide, du zoom des épingles texte courtes et du cache obsolète après rotation ; prise en charge de l’orientation EXIF dans les exports/PDF/collages/vignettes, conservation du DPI Retina en TIFF, repli prioritaire vers Display P3 en large gamme, pile unifiée pour la touche globale `Échap` et correction des vérifications Sparkle en arrière-plan.

## [0.5.0] - 2026-11-25

### Capture, enregistrement et montage Studio plus fluides

- **Défilement dans 4 directions et retardateur souple.** Faites défiler vers le bas, le haut, la gauche ou la droite à vitesse réglable ; modifiez le délai du retardateur directement à l’écran (`D` ou `1`–`5`) et annulez le décompte avec `Échap` ou un clic.
- **Contrôle du micro avant et pendant l’enregistrement.** Vérifiez le niveau du micro en direct avant d’enregistrer, coupez ou réactivez le micro en cours d’enregistrement, mettez en pause ou activez Dessiner sur l’écran depuis la barre des menus, et choisissez la cadence et la taille dans la fenêtre Créer un GIF.
- **Forme d’onde, volume général, recadrage et paquets Studio.** Affichez la forme d’onde audio sur la timeline, réglez le volume général avec fondus d’entrée/sortie et micro-fondus aux coupes, recadrez la vidéo de façon non destructive, déplacez ou redimensionnez les sections de vitesse et de coupe, naviguez avec `J`/`K`/`L`, pincez pour zoomer sur la timeline et exportez ou importez des paquets autonomes `.omsstudio`.

### Annotation, OCR et traduction enrichis

- **Annotation et copie plus rapides.** Double-cliquez sur un outil pour le verrouiller, gardez Masquer en main entre plusieurs tracés, copiez-collez des marques entre éditeurs, prélevez des couleurs sur le rendu composite, choisissez Copier et fermer ou Copier sans fermer (`⌘C`), ajustez le rayon des coins et la force du masquage, et lancez Reconnaître le texte ou Imprimer depuis l’éditeur.
- **Panneau OCR zoomable, édition de tableaux et changement de langue rapide.** Zoomez et déplacez l’image dans le panneau OCR, modifiez les cellules de tableau sur place avec export CSV/TSV (RFC-4180), personnalisez les délimiteurs LaTeX des formules, changez la langue cible directement dans la loupe de traduction, et copiez, enregistrez ou épinglez l’image traduite.
- **Langues OCR et miroirs de modèles.** Choisissez les langues de reconnaissance préférées, activez ou désactivez chaque pack de modèles séparément et définissez un miroir de téléchargement personnalisé dans Réglages.

### Historique, épingles, Accès rapide et automatisation

- **Outils avancés pour l’Historique, les épingles et l’Accès rapide.** Sélection multiple avec `⇧+Flèches`, filtres par date et app, espace disque affiché, annulation de la Corbeille pendant 5 secondes et collages multi-colonnes réorganisables ; cartes d’Accès rapide dans les quatre coins avec fermeture automatique en option ; restauration jusqu’à 5 épingles fermées avec leurs transformations.
- **Raccourcis, schéma URL, Raycast et menu Partager étendus.** Nouvelles actions pour annoter ou traduire une zone, prélever une couleur, mesurer, dessiner sur l’écran, enregistrer le replay et envoyer une image (avec lien renvoyé), commandes Raycast associées, Reconnaître le texte dans le menu Partager, quatre nouveaux raccourcis globaux et gestion des apps refusées.
- **Reconnaissance de code et fiabilité.** Suppression plus fiable des numéros de ligne sur gouttière étroite et préservation de `//` dans les commentaires chinois/japonais, métadonnées DPI Retina dans les PNG et suppression conjointe du paquet `.studio` lors de la mise à la Corbeille.

## [0.4.0] - 2026-11-22

### Plus de possibilités de montage dans Studio

- **Réglez le rythme et le son.** Modifiez la vitesse d’un passage de 0,5× à 4×, ajustez séparément le son du système et celui du micro, et cadrez le zoom sur un point fixe plutôt que de suivre le pointeur.
- **Changez l’arrière-plan.** Floutez ou retirez l’arrière-plan de la caméra et placez l’enregistrement sur une image ou sur une copie floutée de lui-même. L’export conserve le rendu de l’aperçu.
- **Exportez en GIF, ouvrez les MP4 et MOV.** Exportez en GIF un projet monté dans Studio ou ouvrez un MP4 ou un MOV dans la fenêtre d’enregistrement pour le rogner ou créer un GIF.

### Capturer, annoter et partager

- **Loupe et Effacer.** Agrandissez un détail jusqu’à 4× ou recouvrez une zone avec les couleurs qui l’entourent. Les projets utilisant ces marques nécessitent OhMyShot 0.4.0 ou une version ultérieure.
- **Épinglez et partagez sans quitter votre travail.** Épinglez ou envoyez la capture depuis Annoter une zone. Vous pouvez aussi la partager depuis l’éditeur. Les épingles peuvent réapparaître à la réouverture de l’app.
- **Profitez de l’Historique des captures.** Conservez vos favoris au-delà de la durée habituelle, faites glisser ou partagez plusieurs captures à la fois et copiez du texte depuis l’historique ou Accès rapide sans ouvrir le panneau de reconnaissance.
- **Retrouvez les raccourcis sur place.** Appuyez sur ? en sélectionnant une zone ou une fenêtre pour afficher ses touches. Sur l’écran figé, B ajuste le cadre à ce qu’il contient.

### Masquage et sauvegarde plus fiables

- **Ce qui est masqué le reste.** Les flous et les pixellisations superposés utilisent les masquages déjà tracés. Les arrière-plans floutés partent eux aussi de la capture masquée. L’éditeur, les exports et le partage respectent le même ordre.
- **Gardez votre travail si la sauvegarde échoue.** Les annotations faites sur place peuvent toujours s’ouvrir dans l’éditeur si l’historique ne peut pas les enregistrer. Les extraits du replay sont conservés même si l’historique ne peut pas les ajouter.

## [0.3.0] - 2026-11-21

### Tout-en-un : choisissez une fenêtre, mesurez sur place

- **Cliquez sur une fenêtre pour la capturer.** Tout-en-un met en évidence la fenêtre sous le pointeur, et un clic la cadre pour tout type de capture. Un glisser choisit toujours une zone libre.
- **Mesurez depuis la barre.** Appuyez sur M pour mesurer sur l’écran figé sans tout recommencer.
- **Un départ vierge.** Tout-en-un s’ouvre sans rien sélectionner, et L rappelle la dernière zone.

### Des captures soignées

- **Coins arrondis et ombre douce**, comme iShot les donne à chaque capture. Activez-les dans Réglages › Captures d’écran › Arrière-plan.

### Un texte lu tel qu’il apparaît

- **Les lignes restent entières.** Capturer du texte lit une liste de terminal, une liste de réglages ou une ligne de tableau comme une seule ligne, et reconnaît les accolades dans le code.
- **Les écrans ultralarges bien lus.** Un écran ultralarge très dense ne perd ni ne répète plus de lignes.

### Votre travail en sécurité

- **Rien ne se perd en cas d’échec.** Une capture qui ne peut pas aller à la Corbeille reste dans l’Historique des captures, remplacer un enregistrement garde l’ancien jusqu’à ce que le nouveau soit en place, et l’éditeur reste ouvert jusqu’à ce que les modifications soient enregistrées.
- **Des enregistrements qui s’arrêtent proprement.** Quand le disque est plein ou que le fichier ne peut plus être écrit, l’enregistrement s’arrête aussitôt et indique jusqu’où il a été conservé. Studio garde le brouillon d’un enregistrement jusqu’à ce que tout soit enregistré.
- **Des masquages plus efficaces.** Flou et Pixeliser sont plus forts sur les grandes zones.

### Données d’utilisation

- **Les Données d’utilisation sont désormais activées par défaut.** Seuls sont envoyés les nombres quotidiens de captures d’écran, d’enregistrements et de reconnaissances de texte, avec les versions de l’app et de macOS et un identifiant aléatoire qui change chaque jour ; jamais de captures, de texte reconnu ni de noms de fichiers. Désactivez-les dans Réglages › Général › Données d’utilisation, ce qui supprime aussi les nombres non envoyés.

## [0.2.0] - 2026-11-19

### Restez à jour

- **Des mises à jour depuis notre site.** Les informations de mise à jour et les fichiers sont transmis par le site d’OhMyShot, avec GitHub en secours.
- **Des rappels bien visibles.** La nouvelle version reste en tête du menu et une flèche apparaît à côté de l’icône de la barre des menus. Mettez à jour maintenant ou demandez un rappel pour demain.

### Une nouvelle fenêtre de nouveautés

- La fenêtre **Nouveautés** s’ouvre après la mise à jour. Son contenu reste accessible hors ligne.
- Les notes prennent en charge les titres, listes, liens, mises en valeur et blocs de code Markdown, ainsi qu’une bannière personnalisée.

### Choisissez quand mettre à jour

- Les mises à jour sont recherchées au lancement et toutes les six heures. Le téléchargement et le redémarrage nécessitent toujours votre accord.
