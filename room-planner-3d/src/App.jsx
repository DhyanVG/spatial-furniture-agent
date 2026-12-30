import { useState, useMemo } from 'react';
import { Canvas } from '@react-three/fiber';
import { OrbitControls, Grid, Edges } from '@react-three/drei';
import * as THREE from 'three';

// Matches your Salesforce seedFurnitureCatalog.apex SKUs
const CATALOG = [
  { sku: 'SOFA-APT-72', name: 'Apartment Sofa (72")', category: 'Sofa', wIn: 72, dIn: 34, hIn: 32, price: 899, color: '#4A5568' },
  { sku: 'SOFA-MOD-86', name: 'Modern Sofa (86")', category: 'Sofa', wIn: 86, dIn: 38, hIn: 34, price: 1299, color: '#2D3748' },
  { sku: 'SECT-GRAND-124', name: 'Grand Sectional (124")', category: 'Sectional', wIn: 124, dIn: 92, hIn: 35, price: 2699, color: '#5A67D8' },
  { sku: 'TBL-COF-48', name: 'Coffee Table (48")', category: 'Coffee Table', wIn: 48, dIn: 26, hIn: 18, price: 329, color: '#A0522D' },
  { sku: 'TV-MED-64', name: 'Media Console (64")', category: 'TV Stand', wIn: 64, dIn: 18, hIn: 24, price: 499, color: '#718096' },
  { sku: 'RUG-8X10', name: '8x10 Area Rug', category: 'Rug', wIn: 96, dIn: 120, hIn: 1, price: 299, color: '#CBD5E0' },
];

const WALKWAY_BUFFER_FT = 30 / 12; // 30 inches

// Deterministic fit check matching RoomGeometryService.cls
function evaluateFit(item, allItems, room) {
  const isRotated = item.rotationDeg === 90 || item.rotationDeg === 270;
  const effW = (isRotated ? item.dIn : item.wIn) / 12;
  const effD = (isRotated ? item.wIn : item.dIn) / 12;
  const effH = item.hIn / 12;

  const minX = item.x - effW / 2;
  const maxX = item.x + effW / 2;
  const minZ = item.z - effD / 2;
  const maxZ = item.z + effD / 2;

  const halfW = room.widthFt / 2;
  const halfL = room.lengthFt / 2;

  // 1. Wall & ceiling bounds
  if (minX < -halfW || maxX > halfW || minZ < -halfL || maxZ > halfL || effH > room.heightFt) {
    return 'Collision';
  }

  // 2. Furniture-to-furniture AABB collision (Rugs allowed under furniture)
  if (item.category !== 'Rug') {
    for (const other of allItems) {
      if (other.id === item.id || other.category === 'Rug') continue;
      const oRot = other.rotationDeg === 90 || other.rotationDeg === 270;
      const oW = (oRot ? other.dIn : other.wIn) / 12;
      const oD = (oRot ? other.wIn : other.dIn) / 12;

      const overlapX = minX < other.x + oW / 2 && maxX > other.x - oW / 2;
      const overlapZ = minZ < other.z + oD / 2 && maxZ > other.z - oD / 2;
      if (overlapX && overlapZ) return 'Collision';
    }
  }

  // 3. Clearance check
  const minWallClearance = Math.min(halfW - maxX, minX + halfW, halfL - maxZ, minZ + halfL);
  return minWallClearance < WALKWAY_BUFFER_FT ? 'Tight' : 'Optimal';
}

function RoomShell({ widthFt, lengthFt, heightFt, onFloorClick }) {
  return (
    <group>
      {/* Floor */}
      <mesh rotation={[-Math.PI / 2, 0, 0]} position={[0, 0, 0]} onClick={(e) => { e.stopPropagation(); onFloorClick(e.point); }}>
        <planeGeometry args={[widthFt, lengthFt]} />
        <meshStandardMaterial color="#f3f4f6" />
      </mesh>
      <Grid args={[widthFt, lengthFt]} cellSize={1} sectionSize={5} position={[0, 0.01, 0]} fadeDistance={40} />

      {/* 4 Auto-hiding Walls (FrontSide culls whichever wall blocks the camera) */}
      <mesh position={[0, heightFt / 2, -lengthFt / 2]}>
        <planeGeometry args={[widthFt, heightFt]} />
        <meshStandardMaterial color="#e5e7eb" side={THREE.FrontSide} />
      </mesh>
      <mesh position={[0, heightFt / 2, lengthFt / 2]} rotation={[0, Math.PI, 0]}>
        <planeGeometry args={[widthFt, heightFt]} />
        <meshStandardMaterial color="#e5e7eb" side={THREE.FrontSide} />
      </mesh>
      <mesh position={[-widthFt / 2, heightFt / 2, 0]} rotation={[0, Math.PI / 2, 0]}>
        <planeGeometry args={[lengthFt, heightFt]} />
        <meshStandardMaterial color="#d1d5db" side={THREE.FrontSide} />
      </mesh>
      <mesh position={[widthFt / 2, heightFt / 2, 0]} rotation={[0, -Math.PI / 2, 0]}>
        <planeGeometry args={[lengthFt, heightFt]} />
        <meshStandardMaterial color="#d1d5db" side={THREE.FrontSide} />
      </mesh>
    </group>
  );
}

function FurnitureMesh({ item, status, isSelected, onSelect }) {
  const w = item.wIn / 12;
  const d = item.dIn / 12;
  const h = item.hIn / 12;
  const statusColor = status === 'Collision' ? '#ef4444' : status === 'Tight' ? '#f59e0b' : '#22c55e';

  return (
    <mesh
      position={[item.x, h / 2, item.z]}
      rotation={[0, THREE.MathUtils.degToRad(item.rotationDeg), 0]}
      onClick={(e) => { e.stopPropagation(); onSelect(item.id); }}
    >
      <boxGeometry args={[w, h, d]} />
      <meshStandardMaterial color={item.color} opacity={item.category === 'Rug' ? 0.85 : 1} transparent />
      <Edges scale={1.01} color={isSelected ? '#3b82f6' : statusColor} />
    </mesh>
  );
}

export default function App() {
  const [room, setRoom] = useState({ widthFt: 12, lengthFt: 15, heightFt: 9 });
  const [items, setItems] = useState([
    { ...CATALOG[1], id: 'init-1', x: 0, z: -4, rotationDeg: 0 },
    { ...CATALOG[3], id: 'init-2', x: 0, z: -0.5, rotationDeg: 0 },
  ]);
  const [selectedId, setSelectedId] = useState(null);

  const statuses = useMemo(() => {
    const map = {};
    items.forEach((it) => { map[it.id] = evaluateFit(it, items, room); });
    return map;
  }, [items, room]);

  const totalCost = items.reduce((sum, it) => sum + it.price, 0);
  const selectedItem = items.find((i) => i.id === selectedId);

  const addItem = (product) => {
    const newItem = { ...product, id: crypto.randomUUID(), x: 0, z: 0, rotationDeg: 0 };
    setItems((prev) => [...prev, newItem]);
    setSelectedId(newItem.id);
  };

  const moveSelectedTo = (point) => {
    if (!selectedId) return;
    setItems((prev) => prev.map((it) => it.id === selectedId ? { ...it, x: Number(point.x.toFixed(1)), z: Number(point.z.toFixed(1)) } : it));
  };

  const rotateSelected = () => {
    if (!selectedId) return;
    setItems((prev) => prev.map((it) => it.id === selectedId ? { ...it, rotationDeg: (it.rotationDeg + 90) % 360 } : it));
  };

  const removeSelected = () => {
    if (!selectedId) return;
    setItems((prev) => prev.filter((it) => it.id !== selectedId));
    setSelectedId(null);
  };



  return (
    <div style={{ display: 'flex', height: '100vh', fontFamily: 'system-ui, sans-serif' }}>
      {/* Left Control Panel */}
      <div style={{ width: 300, padding: 16, borderRight: '1px solid #ddd', overflowY: 'auto', background: '#fff' }}>
        <h2 style={{ marginTop: 0 }}>Room Dimensions (ft)</h2>
        <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr 1fr', gap: 8, marginBottom: 16 }}>
          <label>W <input type="number" value={room.widthFt} onChange={(e) => setRoom({ ...room, widthFt: +e.target.value })} style={{ width: '100%' }} /></label>
          <label>L <input type="number" value={room.lengthFt} onChange={(e) => setRoom({ ...room, lengthFt: +e.target.value })} style={{ width: '100%' }} /></label>
          <label>H <input type="number" value={room.heightFt} onChange={(e) => setRoom({ ...room, heightFt: +e.target.value })} style={{ width: '100%' }} /></label>
        </div>

        {selectedItem && (
          <div style={{ padding: 10, background: '#f8fafc', border: '1px solid #cbd5e1', borderRadius: 6, marginBottom: 16 }}>
            <strong>{selectedItem.name}</strong>
            <div style={{ fontSize: 12, margin: '4px 0' }}>
              Status: <b>{statuses[selectedItem.id]}</b> • Click anywhere on floor to move
            </div>
            <button onClick={rotateSelected} style={{ marginRight: 8 }}>Rotate 90°</button>
            <button onClick={removeSelected} style={{ color: 'red' }}>Remove</button>
          </div>
        )}

        <h3>Catalog</h3>
        {CATALOG.map((p) => (
          <div key={p.sku} style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', padding: '8px 0', borderBottom: '1px solid #eee' }}>
            <div>
              <div style={{ fontWeight: 600, fontSize: 14 }}>{p.name}</div>
              <div style={{ fontSize: 12, color: '#666' }}>{p.wIn}"×{p.dIn}"×{p.hIn}" • ${p.price}</div>
            </div>
            <button onClick={() => addItem(p)}>+ Add</button>
          </div>
        ))}

        <div style={{ marginTop: 20, paddingTop: 12, borderTop: '2px solid #111' }}>
          <strong>Room Total: ${totalCost.toLocaleString()}</strong>
        </div>
      </div>

      {/* 3D Viewport */}
      <div style={{ flex: 1, background: '#1e293b' }}>
        <Canvas camera={{ position: [14, 14, 14], fov: 45 }}>
          <ambientLight intensity={0.7} />
          <directionalLight position={[10, 20, 10]} intensity={0.8} />
          <RoomShell {...room} onFloorClick={moveSelectedTo} />
          {items.map((item) => (
            <FurnitureMesh
              key={item.id}
              item={item}
              status={statuses[item.id]}
              isSelected={item.id === selectedId}
              onSelect={setSelectedId}
            />
          ))}
          <OrbitControls makeDefault />
        </Canvas>
      </div>
    </div>
  );
}
