package pe.vidrieria.facturador.emision;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

import java.math.BigDecimal;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

/// El 2026-12-18, con la emisión real recién encendida, una factura cuyos
/// importes no cuadraban con el XML hizo que `prepararDocumentos` lanzara. La
/// excepción subía hasta `procesar`, **antes** del bucle de envío, así que las
/// otras cinco facturas ya firmadas y en cola nunca salieron. Desde afuera
/// parecía que SUNAT no contestaba.
@SpringBootTest(properties={"facturador.jwt-secret=worker-tests-secret-that-is-longer-than-32-bytes",
        "facturador.admin-password=temporal-test-password"})
@Testcontainers(disabledWithoutDocker=true)
class EmisionFacturasWorkerTest {
    @Container static final PostgreSQLContainer POSTGRES=new PostgreSQLContainer("postgres:17")
            .withDatabaseName("facturador").withUsername("facturador").withPassword("facturador");
    @DynamicPropertySource static void base(DynamicPropertyRegistry p) {
        p.add("spring.datasource.url",POSTGRES::getJdbcUrl);p.add("spring.datasource.username",POSTGRES::getUsername);
        p.add("spring.datasource.password",POSTGRES::getPassword);
    }

    @Autowired JdbcTemplate jdbc;
    UUID mala,buena;

    @BeforeEach void preparar() {
        jdbc.execute("TRUNCATE emision_documento,resumen_diario_venta,resumen_diario,venta_item,cuota,venta,cliente CASCADE");
        var ahora=java.time.OffsetDateTime.now(); UUID cliente=UUID.randomUUID();
        mala=UUID.randomUUID(); buena=UUID.randomUUID();
        jdbc.update("insert into cliente(id,tipo_documento,numero_documento,nombre,direccion,frecuente,activo,creado_en,actualizado_en) values(?,?,?,?,?,false,true,?,?)",
                cliente,"RUC","20557912879","Cliente Worker","Lima",ahora,ahora);
        insertar(mala,cliente,1);
        insertar(buena,cliente,2);
    }

    @Test void unaFacturaQueNoCuadraNoFrenaALasDemas() {
        var generador=mock(GeneradorXmlSunat.class);
        // La primera revienta como reventó en producción; la segunda está sana.
        when(generador.factura(any())).thenAnswer(llamada -> {
            GeneradorXmlSunat.Factura f=llamada.getArgument(0);
            if(f.correlativo()==1) throw new IllegalArgumentException(
                    "Los totales XML generados no coinciden con los importes fiscales");
            return "<Invoice/>".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        });
        var firmador=mock(FirmadorXmlSunat.class);
        when(firmador.firmar(any())).thenAnswer(l -> l.getArgument(0));
        var worker=new EmisionFacturasWorker(jdbc,generador,firmador,mock(EmisionPort.class),
                mock(EmisionDocumentoService.class),"20000000001","EMPRESA DE PRUEBA");

        assertDoesNotThrow(worker::procesar,"una venta que no cuadra no puede tumbar el trabajo entero");

        Integer documentos=jdbc.queryForObject("select count(*) from emision_documento",Integer.class);
        assertEquals(1,documentos,"la factura sana tiene que quedar preparada igual");
        String archivo=jdbc.queryForObject("select nombre_archivo from emision_documento",String.class);
        assertTrue(archivo.contains("F001-2"),"quedó preparada la que no era: "+archivo);
    }

    /// Lo que de verdad dejó cinco facturas sin informar: el documento está en
    /// CONSULTANDO, `getStatusCdr` revienta —en el beta de SUNAT ese servicio no
    /// existe— y el reenvío nunca llega a correr, así que el documento vuelve a
    /// CONSULTANDO y da la vuelta otra vez, para siempre.
    @Test void siNoSePuedeConsultarElCdrElDocumentoEnConsultandoSeReenvia() {
        documentoEnConsultando(mala,1); documentoEnConsultando(buena,2);
        var emision=mock(EmisionPort.class);
        when(emision.consultarCdrDocumento(any()))
                .thenThrow(new EmisionTimeoutException("No se pudo consultar getStatusCdr antes del reintento",
                        new RuntimeException("org.apache.cxf.binding.soap.SoapFault: Internal Error")));
        when(emision.enviarFactura(any())).thenAnswer(llamada -> {
            EmisionPort.Documento d=llamada.getArgument(0);
            return new EmisionPort.Respuesta("0","La Factura numero F001-1, ha sido aceptada",null,
                    ("CDR de "+d.nombreArchivo()).getBytes(java.nio.charset.StandardCharsets.UTF_8),true);
        });
        var worker=new EmisionFacturasWorker(jdbc,mock(GeneradorXmlSunat.class),mock(FirmadorXmlSunat.class),
                emision,mock(EmisionDocumentoService.class),"20000000001","EMPRESA DE PRUEBA");

        worker.procesar();

        Integer sinCdr=jdbc.queryForObject("select count(*) from emision_documento where estado<>'ACEPTADA' or cdr is null",Integer.class);
        assertEquals(0,sinCdr,"una consulta de CDR que revienta no puede dejar el documento sin reenviar: "
                +jdbc.queryForList("select nombre_archivo,estado,cdr is not null as tiene_cdr from emision_documento"));
        verify(emision,times(2)).enviarFactura(any());
    }

    /// La sonda: el camino REAL de un 1001. SUNAT no lo manda en un CDR sino como SOAP Fault
    /// (`Client.1001`) con HTTP 500, así que acá un servidor local contesta eso y todo lo
    /// demás es de producción: generador, worker, `EmisionDocumentoService`,
    /// `SunatDirectoAdapter` con su cliente SOAP, y la base migrada. Solo la firma es un
    /// doble. Una factura y una nota, porque viajan por el mismo circuito.
    @Test void unSoapFault1001DejaFacturaYNotaEnAtencionYNoSeVuelvenAEnviar() throws Exception {
        UUID nota=insertarNota(buena,1);
        var envios=new java.util.concurrent.atomic.AtomicInteger();
        var sunat=com.sun.net.httpserver.HttpServer.create(new java.net.InetSocketAddress("127.0.0.1",0),0);
        sunat.createContext("/billService",ex -> {
            ex.getRequestBody().readAllBytes(); envios.incrementAndGet();
            byte[] fault=("<soap-env:Envelope xmlns:soap-env=\"http://schemas.xmlsoap.org/soap/envelope/\"><soap-env:Body>"
                    +"<soap-env:Fault><faultcode>soap-env:Client.1001</faultcode><faultstring>ID - El dato SERIE-CORRELATIVO "
                    +"no cumple con el formato</faultstring></soap-env:Fault></soap-env:Body></soap-env:Envelope>")
                    .getBytes(java.nio.charset.StandardCharsets.UTF_8);
            ex.getResponseHeaders().add("Content-Type","text/xml; charset=utf-8");
            ex.sendResponseHeaders(500,fault.length); ex.getResponseBody().write(fault); ex.close();
        });
        sunat.start();
        try {
            var adaptador=new SunatDirectoAdapter("http://127.0.0.1:"+sunat.getAddress().getPort()+"/billService",
                    "20000000001","MODDATOS","MODDATOS","");
            var firmador=mock(FirmadorXmlSunat.class);
            when(firmador.firmar(any())).thenAnswer(l -> l.getArgument(0));
            var worker=new EmisionFacturasWorker(jdbc,new GeneradorXmlSunat(),firmador,adaptador,
                    new EmisionDocumentoService(adaptador),"20000000001","EMPRESA DE PRUEBA");

            worker.procesar();

            assertEquals(3,envios.get(),"las dos facturas y la nota tienen que haber salido una vez");
            for(UUID id:java.util.List.of(mala,buena,nota)) {
                assertEnAtencion(id);
                assertEquals("1001",documento(id).get("respuesta_codigo"));
                assertEquals("NUMERADA",jdbc.queryForObject("select estado from venta where id=?",String.class,id),
                        "no está informada a SUNAT: ni aceptada ni rechazada");
            }

            worker.procesar();
            assertEquals(3,envios.get(),"un documento en REQUIERE_ATENCION no se vuelve a enviar");
        } finally { sunat.stop(0); }
    }

    /// Los bordes de cada rango. Es el mismo criterio que `ResumenTicketWorker.estado`.
    @ParameterizedTest @CsvSource({"0999,CONSULTANDO","1000,REQUIERE_ATENCION","1001,REQUIERE_ATENCION",
            "1999,REQUIERE_ATENCION","2000,RECHAZADA","3999,RECHAZADA","EN_PROCESO,CONSULTANDO"})
    void elCodigoDeSunatDecideElEstado(String codigo,String esperado) {
        soloUnDocumento("CONSULTANDO",0);
        var emision=mock(EmisionPort.class);
        when(emision.enviarFactura(any())).thenReturn(respuesta(codigo));

        trabajador(emision).procesar();

        var doc=documento(mala);
        assertEquals(esperado,doc.get("estado"));
        assertEquals(esperado.equals("CONSULTANDO"),doc.get("siguiente_intento")!=null,
                "solo un estado que se sigue consultando puede tener próximo intento");
    }

    /// Los tres caminos que reprograman: SUNAT contesta algo que no es final, no contesta, o
    /// revienta algo nuestro. Los tres comparten tope y espera con el resumen diario.
    @ParameterizedTest @ValueSource(strings={"excepcion 0100","timeout","fallo interno"})
    void losReintentosEsperanCadaVezMasYSeAgotan(String caso) {
        soloUnDocumento("POR_ENVIAR",0);
        var emision=mock(EmisionPort.class);
        switch(caso) {
            case "timeout" -> when(emision.enviarFactura(any())).thenThrow(new EmisionTimeoutException("timeout",new RuntimeException()));
            case "fallo interno" -> when(emision.enviarFactura(any())).thenThrow(new IllegalStateException("falló algo nuestro"));
            default -> when(emision.enviarFactura(any())).thenReturn(respuesta("0100"));
        }
        var worker=trabajador(emision);
        int[] esperaEnMinutos={1,2,4,8,16,32,32};

        for(int i=0;i<esperaEnMinutos.length;i++) {
            worker.procesar();
            assertEquals(i+1,documento(mala).get("intentos"));
            long segundos=jdbc.queryForObject("select extract(epoch from siguiente_intento-actualizado_en)::bigint from emision_documento where venta_id=?",Long.class,mala);
            assertEquals(esperaEnMinutos[i]*60L,segundos,"espera después del intento "+(i+1));
            jdbc.update("update emision_documento set siguiente_intento=now()-interval '1 second' where venta_id=?",mala);
        }
        worker.procesar();

        assertEnAtencion(mala);
        assertEquals(ResumenDiarioRepository.MAX_INTENTOS,documento(mala).get("intentos"));
        clearInvocations(emision);
        worker.procesar();
        verifyNoInteractions(emision);
    }

    @Test void siSunatAceptaEnElUltimoIntentoQuedaAceptada() {
        soloUnDocumento("CONSULTANDO",ResumenDiarioRepository.MAX_INTENTOS-1);
        var emision=mock(EmisionPort.class);
        when(emision.enviarFactura(any())).thenReturn(aceptada());

        trabajador(emision).procesar();

        assertEquals("ACEPTADA",documento(mala).get("estado"),"el tope no puede tapar un resultado final");
        assertEquals("ACEPTADA",jdbc.queryForObject("select estado from venta where id=?",String.class,mala));
    }

    /// 1033 es "comprobante ya informado": cae en el rango 1000-1999, pero el XML está bien y
    /// SUNAT ya lo tiene. Pasa cuando el primer envío llegó y lo que se perdió fue la
    /// respuesta. Mandarlo a corregir sin mirar el CDR daría por no informada una factura válida.
    @Test void unComprobanteYaInformadoSeResuelveConSuCdr() {
        soloUnDocumento("CONSULTANDO",1);
        var emision=mock(EmisionPort.class);
        when(emision.consultarCdrDocumento(any())).thenReturn(null,aceptada());
        when(emision.enviarFactura(any())).thenReturn(respuesta("1033"));

        trabajador(emision).procesar();

        assertEquals("ACEPTADA",documento(mala).get("estado"));
        assertNotNull(documento(mala).get("cdr"));
    }

    @Test void unComprobanteYaInformadoSinCdrDisponibleRequiereAtencion() {
        soloUnDocumento("CONSULTANDO",1);
        var emision=mock(EmisionPort.class);
        when(emision.enviarFactura(any())).thenReturn(respuesta("1033"));

        trabajador(emision).procesar();

        assertEnAtencion(mala);
        assertEquals("1033",documento(mala).get("respuesta_codigo"));
    }

    private void assertEnAtencion(UUID id) {
        var doc=documento(id);
        assertEquals("REQUIERE_ATENCION",doc.get("estado"));
        assertNull(doc.get("siguiente_intento"),"un estado terminal no tiene próximo intento");
    }

    private java.util.Map<String,Object> documento(UUID id) {
        return jdbc.queryForMap("select * from emision_documento where venta_id=?",id);
    }

    private EmisionFacturasWorker trabajador(EmisionPort emision) {
        return new EmisionFacturasWorker(jdbc,mock(GeneradorXmlSunat.class),mock(FirmadorXmlSunat.class),
                emision,new EmisionDocumentoService(emision),"20000000001","EMPRESA DE PRUEBA");
    }

    private static EmisionPort.Respuesta respuesta(String codigo) {
        return new EmisionPort.Respuesta(codigo,"Respuesta "+codigo,null,null,false);
    }

    private static EmisionPort.Respuesta aceptada() {
        return new EmisionPort.Respuesta("0","Aceptada",null,new byte[]{1},true);
    }

    private void soloUnDocumento(String estado,int intentos) {
        jdbc.update("delete from venta_item where venta_id=?",buena); jdbc.update("delete from venta where id=?",buena);
        documentoEnConsultando(mala,1);
        jdbc.update("update emision_documento set estado=?,intentos=? where venta_id=?",estado,intentos,mala);
    }

    private UUID insertarNota(UUID modificada,int correlativo) {
        UUID nota=UUID.randomUUID(); insertar(nota,jdbc.queryForObject("select cliente_id from venta where id=?",UUID.class,modificada),100+correlativo);
        jdbc.update("update venta set tipo='NOTA_CREDITO_FACTURA',serie='FN01',correlativo=?,documento_modificado_id=?,motivo_codigo='01',motivo_descripcion='Anulación de la operación' where id=?",
                correlativo,modificada,nota);
        return nota;
    }

    private void documentoEnConsultando(UUID ventaId,int correlativo) {
        jdbc.update("insert into emision_documento(venta_id,nombre_archivo,xml_firmado,estado,siguiente_intento) "
                        +"values(?,?,?,'CONSULTANDO',null)",
                ventaId,"20000000001-01-F001-"+correlativo+".xml",
                "<Invoice/>".getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }

    private void insertar(UUID id,UUID cliente,int correlativo) {
        jdbc.update("insert into venta(id,tipo,estado,serie,correlativo,cliente_id,fecha_emision,forma_pago,usar_direccion,op_gravada,igv,total,contenido_hash,creado_en,actualizado_en) "
                        +"values(?,'FACTURA','NUMERADA','F001',?,?,current_date,'CONTADO','CLIENTE',?,?,?,?,now(),now())",
                id,correlativo,cliente,new BigDecimal("104.24"),new BigDecimal("18.76"),new BigDecimal("123.00"),"hash-"+correlativo);
        jdbc.update("insert into venta_item(venta_id,descripcion,unidad_sunat,cantidad,modo_precio,precio_unitario_con_igv,valor_unitario,importe_con_igv,valor_venta,igv) "
                        +"values(?,'Vidrio','UNIDAD',1,'UNITARIO',?,?,?,?,?)",
                id,new BigDecimal("123.000000"),new BigDecimal("104.2372881356"),
                new BigDecimal("123.00"),new BigDecimal("104.24"),new BigDecimal("18.76"));
    }
}
