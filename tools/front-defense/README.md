# Defensa automática del frente para Lekas Foothold

Las once misiones de la rama `defensa-automatica-pve` incorporan el motor. Para jugar, descarga el archivo de tu mapa desde **Missions**, colócalo en la carpeta de misiones de tu instancia de DCS y cárgalo desde el simulador o la lista de misiones del servidor. En una campaña en curso, guarda una copia de tu partida antes de probar la variante. Si usas el Config Manager para volver a empaquetar misiones, el archivo común de esta misma rama incluye la defensa.

## Qué ocurre cuando entras

Al ocupar un avión o helicóptero azul en PvE, la campaña evalúa las bases terrestres del frente. Los espectadores quedan fuera del recuento y dos tripulantes en un mismo avión cuentan como un aparato. La primera evaluación se solicita al entrar y el motor vuelve a comprobar la situación cada 15 segundos de simulación. Puedes seguir con tu propia misión durante el rearmado.

| Aeronaves humanas azules | Patrullas adicionales gestionadas | Refuerzo de guarniciones |
| --- | --- | --- |
| 0 | Se suspenden los nuevos despachos. | Se suspenden las nuevas prioridades. |
| 1 | Hasta 4, compartiendo cobertura entre bases cercanas. | Prioridad máxima y hasta dos trabajos priorizados por evaluación. |
| 2 o 3 | Hasta 2. | Prioridad intermedia y hasta un trabajo por evaluación. |
| 4 o más | La campaña vuelve a sus despachos habituales. | Las reposiciones siguen los tiempos ordinarios para trabajos nuevos. |

Al aumentar la población, el motor espera 60 segundos de estabilidad antes de reducir la ayuda. Si vuelve a quedar un solo aparato, eleva la cobertura en la siguiente evaluación. Una patrulla que regresa puede coincidir temporalmente con su relevo. Se conservan los grupos ya desplegados y los trabajos ya financiados.

**Aire.** Tienen prioridad las bases con columnas rojas en camino, después las colindantes con una zona roja y después las más próximas al enemigo. El motor cuenta las CAP existentes, reutiliza rutas elegibles y puede crear una patrulla de reserva con plantillas azules habilitadas para el mapa y la época. Las órdenes de combate aéreo se limitan al entorno de la base defendida. Una base que cambia de dueño deja de ser un objetivo de defensa. Las bases en retaguardia, los sectores que comparten patrulla y la disponibilidad de pistas influyen en cuántos vuelos verás.

**Tierra.** La campaña cuenta los defensores de suelo que siguen vivos y las columnas de ataque terrestres activas con destino a cada base. Prioriza los trabajos de reparación o construcción de blindados e infantería con suministros de esa base. En una base con solo unidades antiaéreas puede financiar un grupo local de infantería del teatro. Los tiempos de material, el stock disponible, las colas de trabajo y la pérdida de una base siguen teniendo efecto. Las unidades terrestres del motor mantienen la posición que defienden.

## Ajustes del administrador

El modo viene activado en PvE. Estas líneas son opcionales y pueden incluirse después de la inicialización de `GlobalSettings` en la configuración que carga la misión.

```lua
GlobalSettings.frontDefenseEnabled = true
GlobalSettings.frontDefenseSoloPatrols = 4
GlobalSettings.frontDefenseSharedPatrols = 2
```

Usa `false` en el primer ajuste para desactivar los nuevos despachos de defensa. El registro `dcs.log` incluye líneas con `[FrontDefense]` que identifican población, patrullas despachadas y trabajos terrestres priorizados.

## Reproducir el paquete

La base de estas misiones es el commit `f5488a91414ef65aca31cc020055844e14d25991`. Desde un clon de la rama, crea una copia de trabajo de esa revisión y construye en un directorio aparte. Requiere Git y Python 3.9 o posterior.

```sh
git worktree add --detach upstream-source f5488a91414ef65aca31cc020055844e14d25991
python tools/front-defense/package_missions.py --source-dir upstream-source/Missions --output-dir dist/Missions --defense tools/front-defense/lua --hooks tools/front-defense/hooks.json --common-script "upstream-source/Common Scripts/zoneCommanderv2.lua" --output-common "dist/Common Scripts/zoneCommanderv2.lua"
```

El empaquetador comprueba qué recurso ejecuta cada misión, valida las sustituciones contra el original y coteja el contenido de todas las entradas del archivo final. Las pruebas de población, patrullas y guarniciones están en `tools/front-defense/tests` y se pueden ejecutar con Lua 5.1. La prueba terrestre acepta la ruta al Lua común original como segundo argumento para ejercitar el ciclo nativo de suministros.

## Validación de juego

La validación automatizada cubre los archivos de los once escenarios, las transiciones de población, las rutas de reserva, la pérdida de base, el relevo de patrullas y la reposición terrestre. Para calibrar el equilibrio en un servidor dedicado, registra el tiempo entre la entrada del primer piloto y la llegada de la patrulla a estación, los intervalos sin cobertura durante el rearmado, la supervivencia de la base ante una columna y el tiempo de simulación con varios sectores activos. El resultado de cada partida depende de los medios disponibles, el terreno y la IA de DCS.
