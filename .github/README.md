# Fridou TV

Édition personnelle de [VesperTV](https://github.com/NoXqc/VesperTV) pour **Windows x64, Android et Android TV**. La synchronisation chiffrée passe par un relais auto-hébergé sans plafond d’appareils. Fridou TV a sa propre identité et s’installe à côté de la version officielle.

**[Télécharger la dernière version](https://github.com/AngeHell47/VesperTV/releases/latest)** · [Toutes les versions](https://github.com/AngeHell47/VesperTV/releases) · [Code de la personnalisation](https://github.com/AngeHell47/VesperTV/tree/main/selfhost) · [Licence GPLv3](https://github.com/AngeHell47/VesperTV/blob/main/LICENSE)

## Télécharger et installer

| Appareil | Téléchargement direct | Installation |
| --- | --- | --- |
| Android, Android TV | **[FridouTV.apk](https://github.com/AngeHell47/VesperTV/releases/latest/download/FridouTV.apk)** | Installe directement l’APK signé. Il contient les deux lanceurs. |
| Windows 10/11 x64 | **[FridouTV-Windows-x64.zip](https://github.com/AngeHell47/VesperTV/releases/latest/download/FridouTV-Windows-x64.zip)** | Extrais **tout** le dossier et lance `FridouTV.exe`. Garde les DLL et le dossier `data` à côté. |

Ces liens suivent la dernière version complète. Le binaire Windows n’est pas signé. Les [empreintes SHA-256](https://github.com/AngeHell47/VesperTV/releases/latest/download/SHA256SUMS.txt) permettent de vérifier les fichiers téléchargés.

## Récupérer ses données

Les deux applications ont des espaces séparés. Une première installation de Fridou TV ne contacte pas le service officiel pour en extraire les données.

1. Si tu as déjà des favoris, fais une **sauvegarde locale** dans l’application d’origine. Conserve une copie avant d’essayer la migration. Ce fichier JSON peut contenir des identifiants.
2. Sur Windows, place une copie du fichier `vespertv-backup-…json` dans `Documents\Fridou TV`. Sur Android, utilise le sélecteur de fichiers de la restauration. Dans Fridou TV, ouvre **Sauvegarde et appareils → Sauvegarde et restauration** et restaure le fichier sur le premier appareil.
3. Va dans **Sauvegarde et appareils → Synchronisation → Configurer la synchronisation**. Conserve hors ligne le nouveau code de récupération. Le relais ne peut pas le retrouver.
4. Choisis **Associer un appareil**. Sur l’autre appareil, sélectionne **J’ai un code** ou scanne le QR code. Chaque lien fonctionne une fois pendant dix minutes. Répète l’opération pour les autres appareils.

Certaines modifications nécessitent un redémarrage de l’application. Les photos de profil et les playlists importées depuis un fichier restent locales. Les playlists par lien ou compte Xtream, les favoris, les profils et les positions de lecture se synchronisent. Une restauration locale ne supprime aucune ancienne copie hébergée ailleurs.

## Mettre à jour après une évolution du projet officiel

1. Sur [le fork](https://github.com/AngeHell47/VesperTV), utilise **Sync fork → Update branch** sur `main`. Évite **Discard commits**, qui effacerait la personnalisation.
2. Dans [Actions → Fridou TV](https://github.com/AngeHell47/VesperTV/actions/workflows/fridou-tv.yml), clique sur **Run workflow**, laisse `main` et **Tout**, puis confirme. Tu peux aussi choisir une seule plateforme.
3. La publication démarre automatiquement après une compilation réussie. Ouvre [Releases](https://github.com/AngeHell47/VesperTV/releases) et installe le nouvel APK par-dessus l’ancien. Sur Windows, ferme l’application et extrais le nouveau ZIP dans un dossier vide.

**Tout** publie une version complète marquée **Latest**. Un choix limité à Windows ou Android publie une **préversion** de la plateforme choisie.

Le code officiel reste intact dans le dépôt. Le workflow applique la personnalisation sur sa copie avant la compilation. **Une compilation directe de la racine sans préparation produit l’application amont.** Si une mise à jour déplace un point d’intégration, la préparation s’arrête pour permettre une vérification. La compilation ne redéploie pas le VPS.

## Connexions et limites

- La synchronisation et les transferts via Internet utilisent le domaine HTTPS configuré pour le fork. Les clients refusent les redirections des requêtes de synchronisation et les autres serveurs de sauvegarde.
- Les sources ajoutées sont lues directement, y compris les flux, guides, images et redirections des fournisseurs. Ces serveurs voient les requêtes et l’adresse du lecteur. Les outils locaux activés volontairement, comme le partage de fichiers et le transfert sur le même Wi-Fi, restent locaux.
- L’application bloque les principaux services externes intégrés, la remontée des journaux, les mises à jour officielles et le DNS de secours externe. Certaines options amont deviennent indisponibles, dont le suivi externe, les bandes-annonces intégrées, WireGuard et le moteur Usenet. Le filtrage applicatif ne constitue pas un pare-feu système.
- Chaque appareil conserve aussi ses données locales. La limite d’appareils concerne la synchronisation. Les restrictions de lecture simultanée imposées par un fournisseur restent applicables.
- Le serveur retire les appareils inactifs de la liste après 30 jours et supprime la copie synchronisée après 90 jours sans contact. Conserve une sauvegarde indépendante.

Projet dérivé non officiel. Les droits sur le nom et les visuels de VesperTV restent à leurs titulaires. Voir [TRADEMARKS.md](https://github.com/AngeHell47/VesperTV/blob/main/TRADEMARKS.md).
