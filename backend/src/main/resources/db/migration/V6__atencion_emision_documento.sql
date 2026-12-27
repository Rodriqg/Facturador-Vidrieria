-- E27: el circuito individual (facturas y notas) gana el mismo estado terminal que V4 le dio
-- al resumen diario. Contrato modelo-datos.md: REQUIERE_ATENCION es terminal.
ALTER TABLE emision_documento DROP CONSTRAINT emision_documento_estado_check;
ALTER TABLE emision_documento ADD CONSTRAINT emision_documento_estado_check
    CHECK (estado IN ('POR_ENVIAR','CONSULTANDO','ACEPTADA','RECHAZADA','REQUIERE_ATENCION'));

CREATE INDEX ix_emision_documento_requiere_atencion ON emision_documento(actualizado_en)
    WHERE estado = 'REQUIERE_ATENCION';
