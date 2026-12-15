-- ============================================================================
-- EventoMax EFT — Realistic Synthetic Business Baseline (OCI Distribution)
-- ============================================================================
-- Strictly synthetic Chilean B2B event-production data:
--   - ZERO AWS backups, ZERO personal data (PII), ZERO real external emails
--   - RFC 2606 .invalid placeholder domains for synthetic corporate organizers
--   - Consistent catalog stock/reservations, Report KPIs, and Audit timeline
--   - ZERO rows in productions.outbox_events (no replay storm on boot)
--   - ZERO rows in notify.closure_deliveries / notify.closure_documents
--   - Deterministic sequence alignment: productions_id_seq = 5 (next ID = 6)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. CATALOG: Services (8), Equipment (8), Inventory (8)
-- ----------------------------------------------------------------------------
INSERT INTO catalog.service (id, name, description, rate, active) VALUES
  (1, 'Sonido Profesional Line Array', 'Sistema line array de alta potencia con microfonía inalámbrica, monitoreo de escenario y operación técnica certificada.', 850000.00, TRUE),
  (2, 'Iluminación Escénica Robótica DMX', 'Cabezales móviles beam/spot, baños LED arquitectónicos, consolas DMX programables y diseño lumínico integral.', 620000.00, TRUE),
  (3, 'Pantalla LED Gigante P3.9 Outdoor', 'Muro LED modular alta luminosidad IP65 con procesador de video 4K, estructura de soporte y operación en vivo.', 1200000.00, TRUE),
  (4, 'Escenario Estructura Truss Layher', 'Tarima modular certificada con cubierta estructural, barandas reglamentarias, escaleras de acceso y faldón negro.', 1500000.00, TRUE),
  (5, 'Generador Eléctrico Silencioso 150 kVA', 'Grupo electrógeno insonorizado con tablero de transferencia, cableado certificado y técnico eléctrico en terreno.', 450000.00, TRUE),
  (6, 'Streaming y Circuito Cerrado 4K', 'Producción multicámara UHD, conmutación en tiempo real, gráfica corporativa y transmisión redundante.', 780000.00, TRUE),
  (7, 'Carpas y Toldos Estructurales 20x15m', 'Carpa estructural de aluminio anodizado con lona ignífuga certificada, iluminación interior y anclaje técnico.', 950000.00, TRUE),
  (8, 'Seguridad y Control de Acceso Perimetral', 'Acreditación digital, vallas papales perimetrales, señalética de evacuación y coordinación de accesos.', 380000.00, TRUE);

INSERT INTO catalog.equipment (id, name, description, active) VALUES
  (1, 'Consola Digital Allen & Heath dLive S7000', 'Superficie digital de mezcla FOH 36 faders con motor FPGA 96 kHz y redundancia dual.', TRUE),
  (2, 'Caja Acústica Line Array JBL VTX A12', 'Módulo line array dual de 12 pulgadas de alta directividad para recintos corporativos y exteriores.', TRUE),
  (3, 'Subwoofer Activo JBL VTX G28', 'Subwoofer dual de 18 pulgadas con dispersión cardioide para refuerzo subgrave.', TRUE),
  (4, 'Luminaria Robótica Robe BMFL Blade', 'Cabeza móvil de alta potencia con cuchillas de recorte, mezcla CMY y zoom motorizado.', TRUE),
  (5, 'Gabinete Pantalla LED Unilumin P3.9', 'Panel modular LED 500x500 mm pitch 3.9 mm apto para interiores y exteriores.', TRUE),
  (6, 'Tramo Truss Aluminio 30x30 Prolyte H30V (3m)', 'Estructura cuadrada de aluminio certificada para puentes de iluminación y rigging.', TRUE),
  (7, 'Micrófono Inalámbrico Shure Axient Digital AD4Q', 'Sistema receptor digital de 4 canales con transmisores de mano y cintillo de alta estabilidad RF.', TRUE),
  (8, 'Switcher de Video Blackmagic ATEM Constellation 8K', 'Mezclador broadcast multiformato con entradas SDI 12G, multiview y control Ethernet.', TRUE);

-- Inventory totals match active RESERVED sums across seeded productions 2, 3, and 4:
--   EQ 1: 4 avail + 2 res = 6   (P2:1, P3:1)
--   EQ 2: 14 avail + 10 res = 24 (P2:4, P3:4, P4:2)
--   EQ 3: 10 avail + 6 res = 16  (P2:2, P3:2, P4:2)
--   EQ 4: 20 avail + 12 res = 32 (P2:4, P3:4, P4:4)
--   EQ 5: 84 avail + 36 res = 120 (P3:24, P4:12)
--   EQ 6: 44 avail + 16 res = 60  (P2:4, P3:8, P4:4)
--   EQ 7: 8 avail + 4 res = 12    (P2:1, P3:2, P4:1)
--   EQ 8: 3 avail + 1 res = 4     (P3:1)
INSERT INTO catalog.inventory (id, equipment_id, available_qty, reserved_qty, version) VALUES
  (1, 1, 4, 2, 1),
  (2, 2, 14, 10, 1),
  (3, 3, 10, 6, 1),
  (4, 4, 20, 12, 1),
  (5, 5, 84, 36, 1),
  (6, 6, 44, 16, 1),
  (7, 7, 8, 4, 1),
  (8, 8, 3, 1, 1);

-- ----------------------------------------------------------------------------
-- 2. PRODUCTIONS: Synthetic External Corporate Organizers (RFC 2606 .invalid)
--    Non-canonical IDs resolve cleanly via OrganizerDisplayNameResolver
--    (EXTERNAL_CONTACT) with zero PII and zero Entra Graph errors.
-- ----------------------------------------------------------------------------
INSERT INTO productions.organizer_contacts
  (id, organizer_id, email, contact_name, phone, user_oid, active, created_at, updated_at, created_by, updated_by)
VALUES
  (1, 'org-corp-valparaiso', 'coordinacion@puerto-valparaiso-demo.invalid', 'Corporación Logística del Pacífico', '+56 32 210 4100', NULL, TRUE, NOW() - INTERVAL '5 days', NOW() - INTERVAL '5 days', 'system-oci-seed', 'system-oci-seed'),
  (2, 'org-corp-atacama',    'eventos@energia-atacama-demo.invalid',        'Consorcio Energía Limpia Atacama',   '+56 2 2480 5200', NULL, TRUE, NOW() - INTERVAL '5 days', NOW() - INTERVAL '5 days', 'system-oci-seed', 'system-oci-seed'),
  (3, 'org-corp-banca',      'congresos@alianza-ciber-demo.invalid',        'Alianza Chilena de Ciberseguridad',  '+56 2 2590 6300', NULL, TRUE, NOW() - INTERVAL '5 days', NOW() - INTERVAL '5 days', 'system-oci-seed', 'system-oci-seed'),
  (4, 'org-corp-sur',        'produccion@infraestructura-sur-demo.invalid', 'Cámara de Infraestructura Sur',      '+56 41 275 8400', NULL, TRUE, NOW() - INTERVAL '5 days', NOW() - INTERVAL '5 days', 'system-oci-seed', 'system-oci-seed'),
  (5, 'org-corp-mineria',    'simposio@mineria-sostenible-demo.invalid',    'Fundación Minería Sostenible Chile', '+56 2 2670 9500', NULL, TRUE, NOW() - INTERVAL '6 days', NOW() - INTERVAL '2 days', 'system-oci-seed', 'system-oci-seed');

-- 5 Realistic Synthetic Corporate Productions covering all lifecycle phases (IDs 1..5)
INSERT INTO productions.productions
  (id, organizer_id, name, scheduled_at, location, status, created_at, updated_at, crew_id, crew_name)
VALUES
  (1, 'org-corp-valparaiso', 'Cumbre Nacional de Logística Portuaria Valparaíso 2026',
      date_trunc('hour', NOW() + INTERVAL '18 days') + INTERVAL '9 hours',
      'Terminal de Pasajeros VTP, Valparaíso, Región de Valparaíso',
      'SOLICITADO', NOW() - INTERVAL '18 hours', NOW() - INTERVAL '18 hours', NULL, NULL),
  (2, 'org-corp-atacama', 'Foro Empresarial de Energía Limpia Atacama 2026',
      date_trunc('hour', NOW() + INTERVAL '10 days') + INTERVAL '9 hours',
      'Centro de Convenciones Espacio Riesco, Huechuraba, Santiago',
      'CONFIRMADO', NOW() - INTERVAL '48 hours', NOW() - INTERVAL '14 hours', NULL, NULL),
  (3, 'org-corp-banca', 'Congreso Chileno de Ciberseguridad Bancaria 2026',
      date_trunc('hour', NOW() + INTERVAL '4 days') + INTERVAL '8 hours',
      'Hotel W Santiago, Las Condes, Región Metropolitana',
      'EN_MONTAJE', NOW() - INTERVAL '72 hours', NOW() - INTERVAL '10 hours',
      'CREW-RM-001', 'Cuadrilla Técnica Audiovisual Metropolitana'),
  (4, 'org-corp-sur', 'Encuentro de Arquitectura e Infraestructura Sur 2026',
      date_trunc('hour', NOW() + INTERVAL '1 day') + INTERVAL '9 hours',
      'Centro de Eventos SurActivo, Hualpén, Región del Biobío',
      'EN_EJECUCION', NOW() - INTERVAL '96 hours', NOW() - INTERVAL '6 hours',
      'CREW-BIOBIO-001', 'Cuadrilla Técnica Escénica Biobío'),
  (5, 'org-corp-mineria', 'Simposio Internacional de Minería Sostenible 2026',
      date_trunc('hour', NOW() - INTERVAL '2 days') + INTERVAL '9 hours',
      'Parque Titanium, Vitacura, Región Metropolitana',
      'CERRADO', NOW() - INTERVAL '120 hours', NOW() - INTERVAL '20 hours',
      'CREW-RM-002', 'Cuadrilla Integral Producción Metropolitana');

-- Contracted Services for Productions 2, 3, 4, 5
INSERT INTO productions.production_services
  (id, production_id, service_id, service_name, unit_price, contracted_at, reservation_generation)
VALUES
  (1, 2, 1, 'Sonido Profesional Line Array', 850000.00, NOW() - INTERVAL '14 hours', 1),
  (2, 2, 2, 'Iluminación Escénica Robótica DMX', 620000.00, NOW() - INTERVAL '14 hours', 1),
  (3, 3, 1, 'Sonido Profesional Line Array', 850000.00, NOW() - INTERVAL '36 hours', 1),
  (4, 3, 3, 'Pantalla LED Gigante P3.9 Outdoor', 1200000.00, NOW() - INTERVAL '36 hours', 1),
  (5, 3, 6, 'Streaming y Circuito Cerrado 4K', 780000.00, NOW() - INTERVAL '36 hours', 1),
  (6, 4, 1, 'Sonido Profesional Line Array', 850000.00, NOW() - INTERVAL '60 hours', 1),
  (7, 4, 2, 'Iluminación Escénica Robótica DMX', 620000.00, NOW() - INTERVAL '60 hours', 1),
  (8, 4, 3, 'Pantalla LED Gigante P3.9 Outdoor', 1200000.00, NOW() - INTERVAL '60 hours', 1),
  (9, 5, 1, 'Sonido Profesional Line Array', 850000.00, NOW() - INTERVAL '108 hours', 1),
  (10, 5, 4, 'Escenario Estructura Truss Layher', 1500000.00, NOW() - INTERVAL '108 hours', 1),
  (11, 5, 8, 'Seguridad y Control de Acceso Perimetral', 380000.00, NOW() - INTERVAL '108 hours', 1);

-- ----------------------------------------------------------------------------
-- 3. CATALOG RESERVATIONS & GENERATIONS (100% consistent with inventory)
-- ----------------------------------------------------------------------------
INSERT INTO catalog.reservation_generations (production_id, generation, closed) VALUES
  (2, 1, FALSE),
  (3, 1, FALSE),
  (4, 1, FALSE),
  (5, 1, TRUE);

INSERT INTO catalog.production_reservation (id, production_id, equipment_id, quantity, status) VALUES
  -- Production 2 (CONFIRMADO — active RESERVED)
  (1, 2, 1, 1, 'RESERVED'),
  (2, 2, 2, 4, 'RESERVED'),
  (3, 2, 3, 2, 'RESERVED'),
  (4, 2, 4, 4, 'RESERVED'),
  (5, 2, 6, 4, 'RESERVED'),
  (6, 2, 7, 1, 'RESERVED'),
  -- Production 3 (EN_MONTAJE — active RESERVED)
  (7, 3, 1, 1, 'RESERVED'),
  (8, 3, 2, 4, 'RESERVED'),
  (9, 3, 3, 2, 'RESERVED'),
  (10, 3, 4, 4, 'RESERVED'),
  (11, 3, 5, 24, 'RESERVED'),
  (12, 3, 6, 8, 'RESERVED'),
  (13, 3, 7, 2, 'RESERVED'),
  (14, 3, 8, 1, 'RESERVED'),
  -- Production 4 (EN_EJECUCION — active RESERVED)
  (15, 4, 2, 2, 'RESERVED'),
  (16, 4, 3, 2, 'RESERVED'),
  (17, 4, 4, 4, 'RESERVED'),
  (18, 4, 5, 12, 'RESERVED'),
  (19, 4, 6, 4, 'RESERVED'),
  (20, 4, 7, 1, 'RESERVED'),
  -- Production 5 (CERRADO — RELEASED)
  (21, 5, 1, 1, 'RELEASED'),
  (22, 5, 2, 4, 'RELEASED'),
  (23, 5, 6, 8, 'RELEASED');

-- ----------------------------------------------------------------------------
-- 4. NOTIFY: Crew Tickets ONLY for EN_MONTAJE / EN_EJECUCION (ZERO closure rows!)
-- ----------------------------------------------------------------------------
INSERT INTO notify.crew_tickets
  (id, production_id, event_id, production_name, scheduled_at, location, status, instructions, created_at, updated_at)
VALUES
  (1, 3, 'e0000000-0000-4000-8000-000000000004',
      'Congreso Chileno de Ciberseguridad Bancaria 2026',
      date_trunc('hour', NOW() + INTERVAL '4 days') + INTERVAL '8 hours',
      'Hotel W Santiago, Las Condes, Región Metropolitana',
      'EN_MONTAJE',
      'Cuadrilla asignada: Cuadrilla Técnica Audiovisual Metropolitana (CREW-RM-001). Montaje de sonido line array, muro LED P3.9 y circuito cerrado 4K.',
      NOW() - INTERVAL '10 hours', NOW() - INTERVAL '10 hours'),
  (2, 4, 'e0000000-0000-4000-8000-000000000006',
      'Encuentro de Arquitectura e Infraestructura Sur 2026',
      date_trunc('hour', NOW() + INTERVAL '1 day') + INTERVAL '9 hours',
      'Centro de Eventos SurActivo, Hualpén, Región del Biobío',
      'EN_MONTAJE',
      'Cuadrilla asignada: Cuadrilla Técnica Escénica Biobío (CREW-BIOBIO-001). Montaje de refuerzo sonoro, iluminación robótica y pantalla LED.',
      NOW() - INTERVAL '30 hours', NOW() - INTERVAL '30 hours');

-- ----------------------------------------------------------------------------
-- 5. REPORT READ-MODEL: Recent transitions & service hires (populated KPIs!)
-- ----------------------------------------------------------------------------
INSERT INTO report.processed_event (event_id, processed_at) VALUES
  ('e0000000-0000-4000-8000-000000000001'::uuid, NOW() - INTERVAL '18 hours'),
  ('e0000000-0000-4000-8000-000000000002'::uuid, NOW() - INTERVAL '14 hours'),
  ('e0000000-0000-4000-8000-000000000003'::uuid, NOW() - INTERVAL '36 hours'),
  ('e0000000-0000-4000-8000-000000000004'::uuid, NOW() - INTERVAL '10 hours'),
  ('e0000000-0000-4000-8000-000000000005'::uuid, NOW() - INTERVAL '60 hours'),
  ('e0000000-0000-4000-8000-000000000006'::uuid, NOW() - INTERVAL '30 hours'),
  ('e0000000-0000-4000-8000-000000000007'::uuid, NOW() - INTERVAL '6 hours'),
  ('e0000000-0000-4000-8000-000000000008'::uuid, NOW() - INTERVAL '108 hours'),
  ('e0000000-0000-4000-8000-000000000009'::uuid, NOW() - INTERVAL '76 hours'),
  ('e0000000-0000-4000-8000-000000000010'::uuid, NOW() - INTERVAL '48 hours'),
  ('e0000000-0000-4000-8000-000000000011'::uuid, NOW() - INTERVAL '20 hours');

INSERT INTO report.report_production_fact
  (id, event_id, type, production_id, previous_status, new_status, occurred_at)
VALUES
  ('f0000000-0000-4000-8000-000000000001'::uuid, 'e0000000-0000-4000-8000-000000000002'::uuid, 'ProductionConfirmed',          2, 'SOLICITADO',   'CONFIRMADO',   NOW() - INTERVAL '14 hours'),
  ('f0000000-0000-4000-8000-000000000002'::uuid, 'e0000000-0000-4000-8000-000000000003'::uuid, 'ProductionConfirmed',          3, 'SOLICITADO',   'CONFIRMADO',   NOW() - INTERVAL '36 hours'),
  ('f0000000-0000-4000-8000-000000000003'::uuid, 'e0000000-0000-4000-8000-000000000004'::uuid, 'ProductionSetupStarted',       3, 'CONFIRMADO',   'EN_MONTAJE',   NOW() - INTERVAL '10 hours'),
  ('f0000000-0000-4000-8000-000000000004'::uuid, 'e0000000-0000-4000-8000-000000000005'::uuid, 'ProductionConfirmed',          4, 'SOLICITADO',   'CONFIRMADO',   NOW() - INTERVAL '60 hours'),
  ('f0000000-0000-4000-8000-000000000005'::uuid, 'e0000000-0000-4000-8000-000000000006'::uuid, 'ProductionSetupStarted',       4, 'CONFIRMADO',   'EN_MONTAJE',   NOW() - INTERVAL '30 hours'),
  ('f0000000-0000-4000-8000-000000000006'::uuid, 'e0000000-0000-4000-8000-000000000007'::uuid, 'ProductionExecutionStarted',   4, 'EN_MONTAJE',   'EN_EJECUCION', NOW() - INTERVAL '6 hours'),
  ('f0000000-0000-4000-8000-000000000007'::uuid, 'e0000000-0000-4000-8000-000000000008'::uuid, 'ProductionConfirmed',          5, 'SOLICITADO',   'CONFIRMADO',   NOW() - INTERVAL '108 hours'),
  ('f0000000-0000-4000-8000-000000000008'::uuid, 'e0000000-0000-4000-8000-000000000009'::uuid, 'ProductionSetupStarted',       5, 'CONFIRMADO',   'EN_MONTAJE',   NOW() - INTERVAL '76 hours'),
  ('f0000000-0000-4000-8000-000000000009'::uuid, 'e0000000-0000-4000-8000-000000000010'::uuid, 'ProductionExecutionStarted',   5, 'EN_MONTAJE',   'EN_EJECUCION', NOW() - INTERVAL '48 hours'),
  ('f0000000-0000-4000-8000-000000000010'::uuid, 'e0000000-0000-4000-8000-000000000011'::uuid, 'ProductionClosed',             5, 'EN_EJECUCION', 'CERRADO',      NOW() - INTERVAL '20 hours');

INSERT INTO report.report_service_hire_fact
  (id, event_id, production_id, service_id, service_name, unit_price, contracted_at, is_cancelled, cancelled_at)
VALUES
  ('a0000000-0000-4000-8000-000000000001'::uuid, 'e0000000-0000-4000-8000-000000000002'::uuid, 2, 1, 'Sonido Profesional Line Array',           850000.00, NOW() - INTERVAL '14 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000002'::uuid, 'e0000000-0000-4000-8000-000000000002'::uuid, 2, 2, 'Iluminación Escénica Robótica DMX',       620000.00, NOW() - INTERVAL '14 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000003'::uuid, 'e0000000-0000-4000-8000-000000000003'::uuid, 3, 1, 'Sonido Profesional Line Array',           850000.00, NOW() - INTERVAL '36 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000004'::uuid, 'e0000000-0000-4000-8000-000000000003'::uuid, 3, 3, 'Pantalla LED Gigante P3.9 Outdoor',      1200000.00, NOW() - INTERVAL '36 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000005'::uuid, 'e0000000-0000-4000-8000-000000000003'::uuid, 3, 6, 'Streaming y Circuito Cerrado 4K',         780000.00, NOW() - INTERVAL '36 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000006'::uuid, 'e0000000-0000-4000-8000-000000000005'::uuid, 4, 1, 'Sonido Profesional Line Array',           850000.00, NOW() - INTERVAL '60 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000007'::uuid, 'e0000000-0000-4000-8000-000000000005'::uuid, 4, 2, 'Iluminación Escénica Robótica DMX',       620000.00, NOW() - INTERVAL '60 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000008'::uuid, 'e0000000-0000-4000-8000-000000000005'::uuid, 4, 3, 'Pantalla LED Gigante P3.9 Outdoor',      1200000.00, NOW() - INTERVAL '60 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000009'::uuid, 'e0000000-0000-4000-8000-000000000008'::uuid, 5, 1, 'Sonido Profesional Line Array',           850000.00, NOW() - INTERVAL '108 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000010'::uuid, 'e0000000-0000-4000-8000-000000000008'::uuid, 5, 4, 'Escenario Estructura Truss Layher',      1500000.00, NOW() - INTERVAL '108 hours', FALSE, NULL),
  ('a0000000-0000-4000-8000-000000000011'::uuid, 'e0000000-0000-4000-8000-000000000008'::uuid, 5, 8, 'Seguridad y Control de Acceso Perimetral', 380000.00, NOW() - INTERVAL '108 hours', FALSE, NULL);

-- ----------------------------------------------------------------------------
-- 6. AUDIT READ-MODEL: Chronological trace & timeline snapshots
-- ----------------------------------------------------------------------------
INSERT INTO audit.processed_event (event_id, processed_at) VALUES
  ('e0000000-0000-4000-8000-000000000001', NOW() - INTERVAL '18 hours'),
  ('e0000000-0000-4000-8000-000000000002', NOW() - INTERVAL '14 hours'),
  ('e0000000-0000-4000-8000-000000000003', NOW() - INTERVAL '36 hours'),
  ('e0000000-0000-4000-8000-000000000004', NOW() - INTERVAL '10 hours'),
  ('e0000000-0000-4000-8000-000000000005', NOW() - INTERVAL '60 hours'),
  ('e0000000-0000-4000-8000-000000000006', NOW() - INTERVAL '30 hours'),
  ('e0000000-0000-4000-8000-000000000007', NOW() - INTERVAL '6 hours'),
  ('e0000000-0000-4000-8000-000000000008', NOW() - INTERVAL '108 hours'),
  ('e0000000-0000-4000-8000-000000000009', NOW() - INTERVAL '76 hours'),
  ('e0000000-0000-4000-8000-000000000010', NOW() - INTERVAL '48 hours'),
  ('e0000000-0000-4000-8000-000000000011', NOW() - INTERVAL '20 hours');

INSERT INTO audit.audit_event
  (id, event_id, actor, type, event_timestamp, details, trace_id, correlation_id, source, actor_display_name)
VALUES
  (1,  'e0000000-0000-4000-8000-000000000001', 'org-corp-valparaiso', 'ProductionRequested',        NOW() - INTERVAL '18 hours', '{"productionId":1,"name":"Cumbre Nacional de Logística Portuaria Valparaíso 2026","newStatus":"SOLICITADO"}',                                  'tr-seed-0001', 'corr-seed-0001', 'ms-eventomax-productions', 'Corporación Logística del Pacífico'),
  (2,  'e0000000-0000-4000-8000-000000000002', 'ops-direccion-tecnica', 'ProductionConfirmed',      NOW() - INTERVAL '14 hours', '{"productionId":2,"name":"Foro Empresarial de Energía Limpia Atacama 2026","previousStatus":"SOLICITADO","newStatus":"CONFIRMADO"}',          'tr-seed-0002', 'corr-seed-0002', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (3,  'e0000000-0000-4000-8000-000000000003', 'ops-direccion-tecnica', 'ProductionConfirmed',      NOW() - INTERVAL '36 hours', '{"productionId":3,"name":"Congreso Chileno de Ciberseguridad Bancaria 2026","previousStatus":"SOLICITADO","newStatus":"CONFIRMADO"}',         'tr-seed-0003', 'corr-seed-0003', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (4,  'e0000000-0000-4000-8000-000000000004', 'ops-direccion-tecnica', 'ProductionSetupStarted',   NOW() - INTERVAL '10 hours', '{"productionId":3,"name":"Congreso Chileno de Ciberseguridad Bancaria 2026","previousStatus":"CONFIRMADO","newStatus":"EN_MONTAJE"}',         'tr-seed-0004', 'corr-seed-0003', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (5,  'e0000000-0000-4000-8000-000000000005', 'ops-direccion-tecnica', 'ProductionConfirmed',      NOW() - INTERVAL '60 hours', '{"productionId":4,"name":"Encuentro de Arquitectura e Infraestructura Sur 2026","previousStatus":"SOLICITADO","newStatus":"CONFIRMADO"}',     'tr-seed-0005', 'corr-seed-0004', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (6,  'e0000000-0000-4000-8000-000000000006', 'ops-direccion-tecnica', 'ProductionSetupStarted',   NOW() - INTERVAL '30 hours', '{"productionId":4,"name":"Encuentro de Arquitectura e Infraestructura Sur 2026","previousStatus":"CONFIRMADO","newStatus":"EN_MONTAJE"}',     'tr-seed-0006', 'corr-seed-0004', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (7,  'e0000000-0000-4000-8000-000000000007', 'ops-direccion-tecnica', 'ProductionExecutionStarted', NOW() - INTERVAL '6 hours', '{"productionId":4,"name":"Encuentro de Arquitectura e Infraestructura Sur 2026","previousStatus":"EN_MONTAJE","newStatus":"EN_EJECUCION"}',  'tr-seed-0007', 'corr-seed-0004', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (8,  'e0000000-0000-4000-8000-000000000008', 'ops-direccion-tecnica', 'ProductionConfirmed',      NOW() - INTERVAL '108 hours', '{"productionId":5,"name":"Simposio Internacional de Minería Sostenible 2026","previousStatus":"SOLICITADO","newStatus":"CONFIRMADO"}',       'tr-seed-0008', 'corr-seed-0005', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (9,  'e0000000-0000-4000-8000-000000000009', 'ops-direccion-tecnica', 'ProductionSetupStarted',   NOW() - INTERVAL '76 hours', '{"productionId":5,"name":"Simposio Internacional de Minería Sostenible 2026","previousStatus":"CONFIRMADO","newStatus":"EN_MONTAJE"}',        'tr-seed-0009', 'corr-seed-0005', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (10, 'e0000000-0000-4000-8000-000000000010', 'ops-direccion-tecnica', 'ProductionExecutionStarted', NOW() - INTERVAL '48 hours', '{"productionId":5,"name":"Simposio Internacional de Minería Sostenible 2026","previousStatus":"EN_MONTAJE","newStatus":"EN_EJECUCION"}',   'tr-seed-0010', 'corr-seed-0005', 'ms-eventomax-productions', 'Dirección Técnica EventoMax'),
  (11, 'e0000000-0000-4000-8000-000000000011', 'ops-direccion-tecnica', 'ProductionClosed',         NOW() - INTERVAL '20 hours', '{"productionId":5,"name":"Simposio Internacional de Minería Sostenible 2026","previousStatus":"EN_EJECUCION","newStatus":"CERRADO"}',         'tr-seed-0011', 'corr-seed-0005', 'ms-eventomax-productions', 'Dirección Técnica EventoMax');

INSERT INTO audit.production_timeline_snapshot
  (production_id, last_event_id, last_event_type, current_status, production_name, actor, source, trace_id, correlation_id, last_occurred_at, updated_at, details, actor_display_name)
VALUES
  ('1', 'e0000000-0000-4000-8000-000000000001', 'ProductionRequested',        'SOLICITADO',   'Cumbre Nacional de Logística Portuaria Valparaíso 2026', 'org-corp-valparaiso',  'ms-eventomax-productions', 'tr-seed-0001', 'corr-seed-0001', NOW() - INTERVAL '18 hours', NOW() - INTERVAL '18 hours', '{"newStatus":"SOLICITADO"}',   'Corporación Logística del Pacífico'),
  ('2', 'e0000000-0000-4000-8000-000000000002', 'ProductionConfirmed',        'CONFIRMADO',   'Foro Empresarial de Energía Limpia Atacama 2026',        'ops-direccion-tecnica', 'ms-eventomax-productions', 'tr-seed-0002', 'corr-seed-0002', NOW() - INTERVAL '14 hours', NOW() - INTERVAL '14 hours', '{"newStatus":"CONFIRMADO"}',   'Dirección Técnica EventoMax'),
  ('3', 'e0000000-0000-4000-8000-000000000004', 'ProductionSetupStarted',     'EN_MONTAJE',   'Congreso Chileno de Ciberseguridad Bancaria 2026',       'ops-direccion-tecnica', 'ms-eventomax-productions', 'tr-seed-0004', 'corr-seed-0003', NOW() - INTERVAL '10 hours', NOW() - INTERVAL '10 hours', '{"newStatus":"EN_MONTAJE"}',   'Dirección Técnica EventoMax'),
  ('4', 'e0000000-0000-4000-8000-000000000007', 'ProductionExecutionStarted', 'EN_EJECUCION', 'Encuentro de Arquitectura e Infraestructura Sur 2026',   'ops-direccion-tecnica', 'ms-eventomax-productions', 'tr-seed-0007', 'corr-seed-0004', NOW() - INTERVAL '6 hours',  NOW() - INTERVAL '6 hours',  '{"newStatus":"EN_EJECUCION"}', 'Dirección Técnica EventoMax'),
  ('5', 'e0000000-0000-4000-8000-000000000011', 'ProductionClosed',           'CERRADO',      'Simposio Internacional de Minería Sostenible 2026',      'ops-direccion-tecnica', 'ms-eventomax-productions', 'tr-seed-0011', 'corr-seed-0005', NOW() - INTERVAL '20 hours', NOW() - INTERVAL '20 hours', '{"newStatus":"CERRADO"}',      'Dirección Técnica EventoMax');

-- ----------------------------------------------------------------------------
-- 7. DETERMINISTIC SEQUENCE ALIGNMENT (next new production ID = 6)
-- ----------------------------------------------------------------------------
SELECT setval(pg_get_serial_sequence('catalog.service', 'id'), 8, TRUE);
SELECT setval(pg_get_serial_sequence('catalog.equipment', 'id'), 8, TRUE);
SELECT setval(pg_get_serial_sequence('catalog.inventory', 'id'), 8, TRUE);
SELECT setval(pg_get_serial_sequence('catalog.production_reservation', 'id'), (SELECT MAX(id) FROM catalog.production_reservation), TRUE);
SELECT setval(pg_get_serial_sequence('productions.productions', 'id'), 5, TRUE);
SELECT setval(pg_get_serial_sequence('productions.production_services', 'id'), (SELECT MAX(id) FROM productions.production_services), TRUE);
SELECT setval(pg_get_serial_sequence('productions.organizer_contacts', 'id'), (SELECT MAX(id) FROM productions.organizer_contacts), TRUE);
SELECT setval(pg_get_serial_sequence('notify.crew_tickets', 'id'), (SELECT MAX(id) FROM notify.crew_tickets), TRUE);
SELECT setval(pg_get_serial_sequence('audit.audit_event', 'id'), (SELECT MAX(id) FROM audit.audit_event), TRUE);

-- ----------------------------------------------------------------------------
-- 8. IDEMPOTENCY MARKER (written last inside the same transaction)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.eventomax_oci_seed_marker (
  seed_version VARCHAR(64) PRIMARY KEY,
  applied_at   TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO public.eventomax_oci_seed_marker (seed_version)
VALUES ('oci-synthetic-v1.0.0')
ON CONFLICT (seed_version) DO NOTHING;
