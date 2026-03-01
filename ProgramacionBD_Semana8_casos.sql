--********
--*CASO 1*
--********

CREATE OR REPLACE TRIGGER trg_total_consumos
AFTER INSERT OR UPDATE OR DELETE ON consumo
FOR EACH ROW
BEGIN
    --Insert
    IF INSERTING THEN
        UPDATE total_consumos
        SET monto_consumos=NVL(monto_consumos, 0) + :NEW.monto
        WHERE id_huesped = :NEW.id_huesped;
        
    --Update
    ELSIF UPDATING THEN
        UPDATE total_consumos
        SET monto_consumos=NVL(monto_consumos, 0) - :OLD.monto + :NEW.monto
        WHERE id_huesped = :NEW.id_huesped;
        
    --Delete
    ELSIF DELETING THEN
        UPDATE total_consumos
        SET monto_consumos=NVL(monto_consumos, 0) - :OLD.monto
        WHERE id_huesped = :OLD.id_huesped;
        
    END IF;
END;
/

--BLOQUE ANONIMO DE PRUEBA
DECLARE
    v_nuevo_consumo NUMBER;
BEGIN
    -- Obtener siguiente id
    SELECT NVL(MAX(id_consumo),0) + 1
    INTO v_nuevo_consumo
    FROM consumo;

    -- INSERTAR nuevo consumo
    INSERT INTO consumo (id_consumo, id_reserva, id_huesped, monto)
    VALUES (v_nuevo_consumo, 1587, 340006, 150);

    -- ELIMINAR consumo 11473
    DELETE FROM consumo
    WHERE id_consumo = 11473;

    -- ACTUALIZAR consumo 10688
    UPDATE consumo
    SET monto = 95
    WHERE id_consumo = 10688;

    COMMIT;
END;
/

SELECT * FROM consumo WHERE id_huesped=340006; --insertado
SELECT * FROM consumo WHERE id_consumo=11473; --eliminado
SELECT * FROM consumo WHERE id_consumo=10688; --actualizado

SELECT * FROM total_consumos;

--********
--*CASO 2*
--********

--Package spec con encapsulacion de todo el proceso con variables publicas y constructores
CREATE OR REPLACE PACKAGE pkg_cobranza IS

    --variable publica para recuperar el monto
    v_monto_tours NUMBER := 0; --inicialización
    
    --funciones
    FUNCTION fn_monto_tours (p_id_huesped NUMBER)
        RETURN NUMBER;
    FUNCTION fn_agencia     (p_id_huesped NUMBER) 
        RETURN VARCHAR2;
    FUNCTION fn_consumos    (p_id_huesped NUMBER) 
        RETURN NUMBER;
    FUNCTION fn_usd_a_clp   (p_monto_usd NUMBER, p_valor_dolar NUMBER) 
        RETURN NUMBER;
        
    --procedimiento principal
    PROCEDURE sp_proceso_detalle (
      p_fecha_proceso DATE,
      p_valor_dolar   NUMBER
    );
    
END pkg_cobranza;
/

--Package body
CREATE OR REPLACE PACKAGE BODY pkg_cobranza IS

--Subprograma adicional #1 (para eliminar tablas)
PROCEDURE sp_limpiar_tablas
IS
BEGIN
   EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_diario_huespedes';
   EXECUTE IMMEDIATE 'TRUNCATE TABLE reg_errores';
END;

--Subprograma adicional #2 (para convertir usd a pesos)
FUNCTION fn_usd_a_clp (p_monto_usd   NUMBER, p_valor_dolar NUMBER)
    RETURN NUMBER
IS
BEGIN
   RETURN ROUND(p_monto_usd * p_valor_dolar);
END;

-- FUNCIONES OBLIGATORIAS
--a)funcion para determinar monto del tour 
FUNCTION fn_monto_tours (p_id_huesped NUMBER)
    RETURN NUMBER
IS
    v_total NUMBER := 0;
        
BEGIN

    SELECT NVL(SUM(t.valor_tour * ht.num_personas),0) --0 si no ha tomado tours
    INTO v_total
    FROM huesped_tour ht
    JOIN tour t ON ht.id_tour = t.id_tour
    WHERE ht.id_huesped = p_id_huesped;

    v_monto_tours := v_total;

    RETURN v_total;

EXCEPTION
    WHEN OTHERS THEN
        v_monto_tours := 0;
        RETURN 0;
END fn_monto_tours;

--b)funcion que retorna nombre de agencia y almacena errores en REG_ERRORES
FUNCTION fn_agencia 
    (p_id_huesped NUMBER)
RETURN VARCHAR2
IS
    v_nom_agencia agencia.nom_agencia%TYPE;
    v_msg VARCHAR2(300);
    
BEGIN

    SELECT a.nom_agencia
    INTO v_nom_agencia
    FROM huesped h
    JOIN agencia a ON h.id_agencia = a.id_agencia
    WHERE h.id_huesped = p_id_huesped;

    RETURN v_nom_agencia;

EXCEPTION
    WHEN OTHERS THEN

        v_msg := 'Error en la funcion FN_AGENCIA al recuperar la agencia del huesped con Id '
                 || p_id_huesped || ' - ' || SQLERRM;

        INSERT INTO reg_errores (
            id_error,
            nomsubprograma,
            msg_error
        )
        VALUES (
            SQ_ERROR.NEXTVAL,
            'FN_AGENCIA',
            v_msg
        );

        RETURN 'NO REGISTRA AGENCIA';

END fn_agencia;

--c)función que determina monto en dolares de los consumos
FUNCTION fn_consumos 
    (p_id_huesped IN NUMBER)
RETURN NUMBER
IS
    v_monto total_consumos.monto_consumos%TYPE;
    v_msg VARCHAR2(300);
    
BEGIN

    SELECT NVL(monto_consumos,0)
    INTO v_monto
    FROM total_consumos
    WHERE id_huesped = p_id_huesped;

    RETURN v_monto;

EXCEPTION
    WHEN OTHERS THEN
        v_msg := 'Error en la funcion FN_CONSUMOS al recuperar los consumos del cliente con Id '
            || p_id_huesped || ' - ' || SQLERRM;
            
        INSERT INTO reg_errores (
            id_error,
            nomsubprograma,
            msg_error
        )
        VALUES (
            SQ_ERROR.NEXTVAL,
            'FN_CONSUMOS',
            v_msg
        );

        RETURN 0;
        
END fn_consumos;

--PROCEDIMIENTO ALMACENADO OBLIGATORIO
PROCEDURE sp_proceso_detalle (
   p_fecha_proceso DATE,
   p_valor_dolar   NUMBER
)
IS

    CURSOR c_reservas IS
       SELECT 
          r.id_huesped,
          INITCAP(h.appat_huesped || ' ' || h.apmat_huesped || ' ' || h.nom_huesped) AS nombre,
          SUM(r.estadia * (hb.valor_habitacion + hb.valor_minibar)) AS alojamiento --agrupé por huespedes porque me daba errores de violacion de PK
       FROM reserva r
       JOIN huesped h ON r.id_huesped = h.id_huesped
       JOIN detalle_reserva dr ON r.id_reserva = dr.id_reserva
       JOIN habitacion hb ON dr.id_habitacion = hb.id_habitacion
       WHERE r.ingreso + r.estadia = p_fecha_proceso
       GROUP BY 
          r.id_huesped,
          INITCAP(h.appat_huesped || ' ' || h.apmat_huesped || ' ' || h.nom_huesped);

   -- Variables en USD
   v_alojamiento_usd      NUMBER;
   v_consumos_usd         NUMBER;
   v_tours_usd            NUMBER;
   v_valor_persona_usd    NUMBER;
   v_subtotal_usd         NUMBER;
   v_desc_agencia_usd     NUMBER := 0;
   v_total_usd            NUMBER;

   v_agencia              VARCHAR2(50);
   
   v_msg VARCHAR2(300);

BEGIN

   -- llamar a procedimiento de limpiar tablas
   sp_limpiar_tablas;

   FOR reg IN c_reservas LOOP

      BEGIN

         -- valor x persona en dolares
         v_valor_persona_usd := ROUND(35000 / p_valor_dolar);

         -- alojamiento en dolares
         v_alojamiento_usd := reg.alojamiento;

         -- consumos en dolares
         v_consumos_usd := fn_consumos(reg.id_huesped);

         -- tours en dolares
         v_tours_usd := fn_monto_tours(reg.id_huesped);

         -- subtotal en dolares
         v_subtotal_usd := v_alojamiento_usd + v_consumos_usd + v_tours_usd + v_valor_persona_usd;

         -- buscar nombre de agencia con funcion
         v_agencia := fn_agencia(reg.id_huesped);

         -- descuento x agencia 12%
         IF UPPER(v_agencia) = 'VIAJES ALBERTI' THEN
            v_desc_agencia_usd := ROUND(v_subtotal_usd * 0.12);
         ELSE
            v_desc_agencia_usd := 0;
         END IF;

         -- total en usd
         v_total_usd := v_subtotal_usd - v_desc_agencia_usd;

         -- insertar datos finales en pesos chilenos
      INSERT INTO detalle_diario_huespedes
        VALUES (
           reg.id_huesped,
           reg.nombre,
           v_agencia,
           fn_usd_a_clp(v_alojamiento_usd, p_valor_dolar),
           fn_usd_a_clp(v_consumos_usd, p_valor_dolar),
           fn_usd_a_clp(v_tours_usd, p_valor_dolar),
           fn_usd_a_clp(v_subtotal_usd, p_valor_dolar),
           0,
           fn_usd_a_clp(v_desc_agencia_usd, p_valor_dolar),
           fn_usd_a_clp(v_total_usd, p_valor_dolar)
        );

      EXCEPTION
         WHEN OTHERS THEN
         
            v_msg := 'Error al procesar huesped ' || reg.id_huesped || ' - ' || SQLERRM;         
         
            INSERT INTO reg_errores
            VALUES (
               SQ_ERROR.NEXTVAL,
               'SP_PROCESO_DETALLE',
               v_msg
            );
      END;

   END LOOP;

END sp_proceso_detalle;

END pkg_cobranza;
/

--BLOQUE ANONIMO CON EJECUCION DE PRUEBA
BEGIN
   pkg_cobranza.sp_proceso_detalle(
      TO_DATE('18/08/2021','DD/MM/YYYY'),
      915
   );
END;
/

--Consulta de tablas
SELECT * FROM detalle_diario_huespedes;
SELECT * FROM reg_errores;