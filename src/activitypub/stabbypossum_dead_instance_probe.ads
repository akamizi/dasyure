--  The weekly knock on every dead instance's door.
--
--  An answer at a well-known URL proves little -- Matrix and others serve
--  webfinger too, and a domain can change hands -- so a host is raised
--  only by a nodeinfo, on its own host, that says it speaks ActivityPub.
--  A host that came back and never writes to us, and that this probe
--  does not recognise, is one of the many instances we do not know: no
--  loss.
package Stabbypossum_Dead_Instance_Probe is

   --  Probes every dead host once, and logs how many were raised.
   procedure Run;

end Stabbypossum_Dead_Instance_Probe;
