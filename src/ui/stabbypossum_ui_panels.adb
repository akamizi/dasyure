package body Stabbypossum_UI_Panels is

   procedure Resolve
     (Slug  : String;
      Found : out Boolean;
      Which : out Panel) is
   begin
      Found := False;
      Which := Profile;
      for P in Panel loop
         if Layout (P).Slug.all = Slug then
            Found := True;
            Which := P;
            return;
         end if;
      end loop;
   end Resolve;

end Stabbypossum_UI_Panels;
