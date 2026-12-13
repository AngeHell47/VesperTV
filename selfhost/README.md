# Maintenance de Fridou TV

## Organisation du fork

La branche `main` suit le projet amont par fusion. Les ajouts se trouvent dans `selfhost/`, `.github/README.md` et les workflows `.github/workflows/fridou-*.yml`. Le script de préparation vérifie les points de modification et s’arrête en cas de divergence. Toujours le lancer sur une copie de travail jetable. Les sources générées ne se committent pas.

Le workflow manuel utilise la variable de dépôt `FRIDOU_HOST`, un nom DNS sans protocole ni chemin. Ce nom figure dans les applications. Il est public. Aucun identifiant SSH n’est nécessaire dans Actions.

La signature APK se fait dans un job distinct, sans checkout du projet. L’environnement `fridou-sign` accepte la branche `main`. Il contient `FRIDOU_STORE` (PKCS#12 encodé en base64, alias `fridoutv`) et `FRIDOU_PASS`. Conserver hors ligne une copie sûre de la clé et de son mot de passe. Ne pas les remplacer à chaque compilation. L’empreinte publique est vérifiée dans le workflow et publiée par le relais pour les Android App Links. Contrôler les changements de workflows et les accès à cet environnement après les fusions amont.

## Publication

Après chaque compilation réussie sur `main`, [Publication Fridou TV](https://github.com/AngeHell47/VesperTV/actions/workflows/fridou-release.yml) vérifie les empreintes des archives et publie les fichiers dans [Releases](https://github.com/AngeHell47/VesperTV/releases). Le tag `fridou-v<version>-r<numéro>` désigne le commit compilé. Une compilation partielle devient une préversion, ce qui préserve les deux liens de la dernière version complète.

Pour reprendre une publication interrompue sans recompiler, lance **Publication Fridou TV → Run workflow** sur `main`. Copie le nombre après `/actions/runs/` dans l’URL de la compilation réussie. Une version déjà publiée reste intacte. Si les archives intermédiaires ont expiré, relance **Fridou TV**.

## Tests

Dans une copie propre, avec Python 3.11 ou plus récent et le SDK Flutter indiqué dans le workflow, définir `FRIDOU_HOST` dans l’environnement puis exécuter les commandes suivantes.

```sh
python selfhost/server/build.py build/relay
python -B selfhost/server/smoke.py build/relay
python selfhost/prepare.py
flutter pub get
flutter test test/fridou_test.dart
```

Le test Python lance le relais préparé sur la boucle locale avec un répertoire temporaire. Il vérifie huit appareils, les versions concurrentes, la suppression d’un appareil, la commande de lecture et la réinitialisation. Les tests Flutter utilisent des réponses simulées par défaut. Définir `FRIDOU_LIVE=1` pour faire aussi les tests chiffrés sur son propre serveur avec des données aléatoires jetables. Le test distant Python s’exécute avec `python -B selfhost/server/smoke.py "https://$FRIDOU_HOST"`.

Les tests historiques qui imposent quatre appareils ou réaffectent la variable du relais à un serveur HTTP local se lancent sur le code amont avant la préparation. L’origine de transfert de Fridou TV est une constante HTTPS.

## Serveur

La configuration actuelle utilise Nginx, Certbot et un service systemd `fridoutv` sans privilèges. Le processus écoute sur `127.0.0.1:8930`. L’accès public passe par Nginx. La racine affiche le guide d’association. `/health` vérifie la réponse du service en servant les données publiques d’association Android. Les routes de synchronisation, de transfert et d’ajout de playlist sont ouvertes. Les routes de journaux, d’IA, d’assistance distante et d’OAuth ne sont pas publiées.

- Le code se trouve dans `/var/www/<répertoire>/current`, un lien vers une version datée. Les données persistantes résident dans `/var/lib/fridoutv`, hors du site.
- Le protocole est sans compte. Toute personne pouvant joindre le relais peut créer son propre espace chiffré. Le nom de domaine et l’en-tête d’application ne sont pas des secrets. Les codes privés permettent de rejoindre une synchronisation. Ne jamais les publier. Pour limiter les inscriptions, une authentification distincte serait nécessaire.
- Chaque instantané chiffré peut atteindre 4 Mio, un transfert 8 Mio. Le plafond de stockage cumulé configuré est de 128 Mio. En cas de réponse 507, contrôler l’espace avant de le relever. Les limites de débit et l’expiration sont maintenues.
- Pour sauvegarder l’instance, conserver une copie privée et cohérente de `/var/lib/fridoutv` et les codes de récupération à part. Les sauvegardes locales JSON de l’application contiennent potentiellement des identifiants en clair.

### Mise à jour du service

Un changement d’interface ou une mise à jour du lecteur ne nécessite pas de toucher au serveur. Lors d’un changement de protocole, examiner les différences dans `tools/pair_relay`. Construire avec `FRIDOU_DIRECTORY` égal au nom exact du répertoire sous `/var/www` (respecter la casse), puis tester le paquet comme ci-dessus. Transférer uniquement le contenu de `build/relay` dans un nouveau répertoire de version via un alias SSH.

Vérifier le lien `current` et garder la version précédente. Basculer le lien vers la nouvelle version, installer si nécessaire `fridoutv.service` dans `/etc/systemd/system`, puis exécuter `systemctl daemon-reload` et `systemctl restart fridoutv`. Si la configuration du site évolue, utiliser `http.conf` et `https.conf` ensemble dans le site dédié, vérifier `nginx -t` et recharger Nginx. Certbot utilise le webroot `acme` à côté de `current`. Contrôler le service, le certificat, les Android App Links et le test distant avant de retirer une ancienne version. Pour revenir en arrière, restaurer le lien, les éventuelles configurations précédentes et redémarrer le service. Ne pas écraser le répertoire d’état.
