// Met à jour la variable avec la date/heure actuelle
const vars = await Homey.logic.getVariables();
const myVar = Object.values(vars).find((v) => v.name === "last_trigger_update");

if (!myVar) {
  throw new Error('Variable "last_trigger_update" introuvable');
}

await Homey.logic.updateVariable({
  id: myVar.id,
  variable: {
    value: new Date().toISOString(),
  },
});

// === Configuration ===
// Remplace les noms par les vrais noms de tes périphériques Homey
const SENSOR_NAMES = {
  chambre: "ts_ble_chambre_4c",
  salon: "ts_ble_salon_63",
  // couloir: "ts_zb_45aa6", // dead, use salon instead
  couloir: "ts_ble_salon_63",
  bureau: "ts_ble_bureau_28",
};

// Remplace localhost par l'IP ou le nom réseau réel du serveur API
const API_URL = "http://192.168.0.149:30055/update-radiator";
// const API_URL = "http://192.168.0.133:30055/update-radiator";

// === Récupération des appareils ===
const devices = await Homey.devices.getDevices();

function getTemperatureByName(deviceName) {
  const device = Object.values(devices).find((d) => d.name === deviceName);

  if (!device) {
    throw new Error(`Périphérique introuvable : ${deviceName}`);
  }

  const value = device.capabilitiesObj?.measure_temperature?.value;

  if (value === undefined || value === null) {
    throw new Error(`Température indisponible pour : ${deviceName}`);
  }

  return value;
}

try {
  const payload = {
    chambre: getTemperatureByName(SENSOR_NAMES.chambre),
    salon: getTemperatureByName(SENSOR_NAMES.salon),
    couloir: getTemperatureByName(SENSOR_NAMES.couloir),
    bureau: getTemperatureByName(SENSOR_NAMES.bureau),
  };

  console.log("Payload envoyé :", JSON.stringify(payload));

  const response = await fetch(API_URL, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
    },
    body: JSON.stringify(payload),
  });

  const responseText = await response.text();

  console.log(`Statut HTTP : ${response.status}`);
  console.log(`Réponse API : ${responseText}`);

  if (!response.ok) {
    throw new Error(`Erreur API HTTP ${response.status}`);
  }

  return payload;
} catch (err) {
  console.error("Erreur :", err.message);
  throw err;
}
